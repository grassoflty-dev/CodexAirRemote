#include "thread_mic.h"
#include "thread_link.h"
#include "app_busy.h"
#include "board.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdatomic.h>

enum
{
    SAMPLES = 320,
    MAX_FRAMES = 3000,
    AUDIO_RETRY_MS = 60,
    AUDIO_RETRY_DELAY_MS = 4
};

typedef struct
{
    uint32_t id;
    uint16_t sequence;
    uint16_t samples;
    uint8_t packed[SAMPLES / 2];
} mic_packet_t;

static atomic_bool running;
static atomic_bool stop;
static atomic_bool sending;
static atomic_uchar result;
static atomic_uchar level;
static uint32_t recording_id;

_Static_assert(sizeof(mic_packet_t) == 168, "mic packet layout");

/* IMA ADPCM 连续状态，高半字节在前，与 Windows 端 audioop 解码顺序一致。 */
static uint8_t encode(int sample, int *predictor, int *index)
{
    static const int steps[] =
    {
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
        598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878,
        2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
        6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767
    };
    static const int changes[] = {-1, -1, -1, -1, 2, 4, 6, 8};
    int step = steps[*index];
    int difference = sample - *predictor;
    int delta = step >> 3;
    uint8_t code = difference < 0 ? 8 : 0;

    if (difference < 0)
    {
        difference = -difference;
    }
    for (int bit = 4; bit > 0; bit >>= 1)
    {
        if (difference >= step)
        {
            code |= bit;
            difference -= step;
            delta += step;
        }
        step >>= 1;
    }
    *predictor += code & 8 ? -delta : delta;
    if (*predictor > INT16_MAX)
    {
        *predictor = INT16_MAX;
    }
    if (*predictor < INT16_MIN)
    {
        *predictor = INT16_MIN;
    }
    *index += changes[code & 7];
    if (*index < 0)
    {
        *index = 0;
    }
    if (*index > 88)
    {
        *index = 88;
    }

    return code;
}

/* 只重试尚未入队的同一帧，等待上限小于 I2S DMA 缓冲时长。 */
static thread_mic_result_t send_frame(mic_packet_t *packet)
{
    int64_t deadline = esp_timer_get_time() + AUDIO_RETRY_MS * 1000;
    esp_err_t status;

    for (;;)
    {
        status = thread_link_audio(packet, sizeof(*packet));
        if (status == ESP_OK)
        {
            return THREAD_MIC_OK;
        }
        if (status != ESP_ERR_TIMEOUT && status != ESP_FAIL && status != ESP_ERR_NO_MEM)
        {
            return THREAD_MIC_LINK_LOST;
        }
        if (atomic_load(&stop) && !atomic_load(&sending))
        {
            return THREAD_MIC_OK;
        }
        if (esp_timer_get_time() >= deadline)
        {
            return THREAD_MIC_BLE_BUSY;
        }
        vTaskDelay(pdMS_TO_TICKS(AUDIO_RETRY_DELAY_MS));
    }
}

static void capture(void *arg)
{
    esp_codec_dev_handle_t mic = board_microphone();
    int16_t stereo[SAMPLES * 2];
    mic_packet_t packet = {.id = recording_id, .samples = SAMPLES};
    int predictor = 0;
    int index = 0;
    thread_mic_result_t outcome = THREAD_MIC_OK;

    if (!mic || esp_codec_dev_set_in_gain(mic, 25) != ESP_CODEC_DEV_OK)
    {
        outcome = THREAD_MIC_READ_ERROR;
    }

    while (outcome == THREAD_MIC_OK && !atomic_load(&stop) && packet.sequence < MAX_FRAMES)
    {
        unsigned int peak = 0;

        if (esp_codec_dev_read(mic, stereo, sizeof(stereo)) != ESP_CODEC_DEV_OK)
        {
            outcome = THREAD_MIC_READ_ERROR;
            break;
        }
        for (int i = 0; i < SAMPLES; i += 2)
        {
            int left = (stereo[2 * i] + stereo[2 * i + 1]) / 2;
            int right = (stereo[2 * i + 2] + stereo[2 * i + 3]) / 2;
            uint8_t high = encode(left, &predictor, &index);
            uint8_t low = encode(right, &predictor, &index);
            unsigned int amplitude = left < 0 ? -left : left;
            unsigned int other = right < 0 ? -right : right;

            if (other > amplitude)
            {
                amplitude = other;
            }
            if (amplitude > peak)
            {
                peak = amplitude;
            }
            packet.packed[i / 2] = (high << 4) | low;
        }
        atomic_store(&level, peak > 8192 ? 100 : peak * 100 / 8192);
        outcome = send_frame(&packet);
        packet.sequence++;
    }
    if (outcome == THREAD_MIC_OK && atomic_load(&sending))
    {
        packet.samples = 0;
        outcome = send_frame(&packet);
    }
    if (outcome == THREAD_MIC_OK && !atomic_load(&stop))
    {
        outcome = THREAD_MIC_LIMIT;
    }
    atomic_store(&result, outcome);
    app_busy_release(APP_BUSY_VOICE);
    atomic_store(&running, false);
    vTaskDelete(NULL);
}

bool thread_mic_start(uint32_t id)
{
    if (atomic_load(&running) || !board_microphone() || !thread_link_audio_ready())
    {
        return false;
    }
    recording_id = id;
    atomic_store(&level, 0);
    atomic_store(&result, THREAD_MIC_OK);
    atomic_store(&sending, false);
    atomic_store(&stop, false);
    atomic_store(&running, true);
    app_busy_acquire(APP_BUSY_VOICE);
    if (xTaskCreate(capture, "thread_mic", 5120, NULL, 5, NULL) != pdPASS)
    {
        app_busy_release(APP_BUSY_VOICE);
        atomic_store(&running, false);

        return false;
    }

    return true;
}

void thread_mic_stop(bool send)
{
    atomic_store(&sending, send);
    atomic_store(&stop, true);
}

uint8_t thread_mic_level(void)
{
    return atomic_load(&level);
}

bool thread_mic_running(void)
{
    return atomic_load(&running);
}

thread_mic_result_t thread_mic_result(void)
{
    return atomic_load(&result);
}
