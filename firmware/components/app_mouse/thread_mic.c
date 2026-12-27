#include "thread_mic.h"
#include "thread_link.h"
#include "app_busy.h"
#include "board.h"
#include "ble_mouse.h"
#include "driver/usb_serial_jtag.h"
#include "freertos/queue.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdatomic.h>

enum
{
    SAMPLES = 320,
    MAX_FRAMES = 3000,
    AUDIO_QUEUE_FRAMES = 32,
    AUDIO_RETRY_MS = 640,
    AUDIO_REPORT_FRAMES = 100,
    AUDIO_PROGRESS = 10,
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
static QueueHandle_t audio_queue;
static uint16_t retries;
static uint16_t longest_wait;
static uint16_t frames_sent;
static atomic_uchar queue_peak;
static uint8_t error_mask;

typedef struct
{
    uint32_t magic;
    uint8_t phase;
    uint8_t power;
    int8_t rssi;
    uint8_t peak;
    uint16_t system_mv;
    uint16_t battery_mv;
    uint16_t interval;
    uint16_t latency;
    uint16_t wait_ms;
    uint16_t retries;
    uint16_t frames;
    uint8_t reason;
    uint8_t errors;
    uint16_t tx_length;
    uint16_t elapsed_ms;
} audio_diagnostics_t;

static audio_diagnostics_t deferred_report;
static bool deferred_valid;
static int64_t recording_started;

_Static_assert(sizeof(audio_diagnostics_t) == 28, "diagnostics packet layout");

/* ARD1 独立通知只包含数值。USB 未连接时同样能通过 BLE 传给桥接程序。 */
void thread_mic_diagnostics(uint8_t phase, uint8_t reason)
{
    audio_diagnostics_t report = {.magic = 0x31445241, .phase = phase, .reason = reason};
    bool powered;

    if (phase == THREAD_START && deferred_valid)
    {
        deferred_valid = thread_link_audio(&deferred_report, sizeof(deferred_report)) != ESP_OK;
    }
    powered = board_power_snapshot(&report.system_mv, &report.battery_mv);
    report.power = (powered ? 1 : 0) | (usb_serial_jtag_is_connected() ? 2 : 0);
    ble_mouse_link_stats(&report.rssi, &report.interval, &report.latency);
    report.tx_length = ble_mouse_tx_length();
    if (phase == THREAD_START || phase == AUDIO_PROGRESS)
    {
        ble_mouse_sample_rssi();
    }
    if (phase == AUDIO_PROGRESS || (phase != THREAD_START && !atomic_load(&running)))
    {
        report.peak = atomic_load(&queue_peak);
        report.retries = retries;
        report.wait_ms = longest_wait;
        report.frames = frames_sent;
        report.errors = error_mask;
        report.elapsed_ms = (uint16_t)((esp_timer_get_time() - recording_started) / 1000);
    }
    if (thread_link_audio(&report, sizeof(report)) != ESP_OK && phase == THREAD_CANCEL && reason)
    {
        deferred_report = report;
        deferred_valid = true;
    }
}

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

/* 只重试未入队的同一帧，采集任务在等待期间继续写入有界队列。 */
static thread_mic_result_t send_frame(mic_packet_t *packet)
{
    int64_t started = esp_timer_get_time();
    int64_t deadline = started + AUDIO_RETRY_MS * 1000;
    uint16_t elapsed;
    esp_err_t status;

    for (;;)
    {
        status = thread_link_audio(packet, sizeof(*packet));
        elapsed = (uint16_t)((esp_timer_get_time() - started) / 1000);
        if (elapsed > longest_wait)
        {
            longest_wait = elapsed;
        }
        if (status == ESP_OK)
        {
            return THREAD_MIC_OK;
        }
        if (status != ESP_ERR_TIMEOUT && status != ESP_FAIL && status != ESP_ERR_NO_MEM)
        {
            return THREAD_MIC_LINK_LOST;
        }
        if (retries == 0)
        {
            ble_mouse_sample_rssi();
        }
        if (retries < UINT16_MAX)
        {
            retries++;
        }
        if (status == ESP_ERR_TIMEOUT)
        {
            error_mask |= 1;
        }
        else if (status == ESP_FAIL)
        {
            error_mask |= 2;
        }
        else
        {
            error_mask |= 4;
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

/* 零样本包是队列结束标志。仅在用户确认发送且录音完整时向主机发送它。 */
static void transmit(void *arg)
{
    TaskHandle_t producer = (TaskHandle_t)arg;
    mic_packet_t packet;
    thread_mic_result_t outcome;

    for (;;)
    {
        xQueueReceive(audio_queue, &packet, portMAX_DELAY);
        if (atomic_load(&result) == THREAD_MIC_OK && (!atomic_load(&stop) || atomic_load(&sending)))
        {
            outcome = send_frame(&packet);
            if (outcome != THREAD_MIC_OK)
            {
                atomic_store(&result, outcome);
                atomic_store(&stop, true);
            }
            else if (packet.samples)
            {
                frames_sent++;
                if (frames_sent % AUDIO_REPORT_FRAMES == 0)
                {
                    thread_mic_diagnostics(AUDIO_PROGRESS, THREAD_MIC_OK);
                }
            }
        }
        if (!packet.samples)
        {
            break;
        }
    }
    xTaskNotifyGive(producer);
    vTaskDelete(NULL);
}

static void capture(void *arg)
{
    esp_codec_dev_handle_t mic = board_microphone();
    int16_t stereo[SAMPLES * 2];
    mic_packet_t packet = {.id = recording_id, .samples = SAMPLES};
    int predictor = 0;
    int index = 0;
    thread_mic_result_t outcome = THREAD_MIC_OK;
    UBaseType_t depth;
    bool worker_started;

    worker_started = xTaskCreate(transmit, "mic_tx", 3072, xTaskGetCurrentTaskHandle(), 5, NULL) == pdPASS;
    if (!worker_started)
    {
        outcome = THREAD_MIC_START_ERROR;
    }

    if (worker_started && (!mic || esp_codec_dev_set_in_gain(mic, 25) != ESP_CODEC_DEV_OK))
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
        if (xQueueSend(audio_queue, &packet, 0) != pdTRUE)
        {
            outcome = THREAD_MIC_QUEUE_FULL;
            atomic_store(&queue_peak, AUDIO_QUEUE_FRAMES);
            break;
        }
        depth = uxQueueMessagesWaiting(audio_queue);
        if (depth > atomic_load(&queue_peak))
        {
            atomic_store(&queue_peak, depth);
        }
        packet.sequence++;
    }
    if (outcome == THREAD_MIC_OK && !atomic_load(&stop))
    {
        outcome = THREAD_MIC_LIMIT;
    }
    if (outcome != THREAD_MIC_OK && outcome != THREAD_MIC_LIMIT)
    {
        atomic_store(&result, outcome);
    }
    if (worker_started)
    {
        packet.samples = 0;
        xQueueSend(audio_queue, &packet, portMAX_DELAY);
        ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
    }
    if (outcome == THREAD_MIC_LIMIT && atomic_load(&result) == THREAD_MIC_OK)
    {
        atomic_store(&result, THREAD_MIC_LIMIT);
    }
    vQueueDelete(audio_queue);
    audio_queue = NULL;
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
    audio_queue = xQueueCreate(AUDIO_QUEUE_FRAMES, sizeof(mic_packet_t));
    if (!audio_queue)
    {
        return false;
    }
    ble_mouse_prepare_audio();
    recording_id = id;
    recording_started = esp_timer_get_time();
    retries = 0;
    longest_wait = 0;
    frames_sent = 0;
    atomic_store(&queue_peak, 0);
    error_mask = 0;
    atomic_store(&level, 0);
    atomic_store(&result, THREAD_MIC_OK);
    atomic_store(&sending, false);
    atomic_store(&stop, false);
    atomic_store(&running, true);
    app_busy_acquire(APP_BUSY_VOICE);
    if (xTaskCreate(capture, "thread_mic", 5120, NULL, 5, NULL) != pdPASS)
    {
        vQueueDelete(audio_queue);
        audio_queue = NULL;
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
