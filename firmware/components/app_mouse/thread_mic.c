#include "thread_mic.h"
#include "thread_link.h"
#include "app_busy.h"
#include "board.h"
#include "ble_mouse.h"
#include "driver/usb_serial_jtag.h"
#include "freertos/queue.h"
#include "esp_timer.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdatomic.h>

enum
{
#if CONFIG_AIRREMOTE_AUDIO_25MS
    FRAME_MS = 25,
#else
    FRAME_MS = 20,
#endif
    SAMPLES = 16 * FRAME_MS,
    MAX_FRAMES = 60000 / FRAME_MS,
    AUDIO_QUEUE_FRAMES = 64,
    AUDIO_QUEUE_MIN = 32,
    AUDIO_ACK_TIMEOUT_MS = 300,
    AUDIO_RESERVE_BYTES = 12288,
    AUDIO_REPORT_FRAMES = 2000 / FRAME_MS,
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
static mic_packet_t *audio_queue;
static uint16_t capacity;
static atomic_uint produced;
static atomic_uint released;
static atomic_bool finished;
static bool resumable;
static atomic_ushort retries;
static atomic_ushort longest_wait;
static atomic_ushort frames_sent;
static atomic_uchar queue_peak;
static atomic_uchar error_mask;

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
    uint16_t heap_free;
    uint16_t heap_largest;
    uint16_t heap_min;
    uint8_t slots;
    uint8_t frame_ms;
} audio_diagnostics_t;

static QueueHandle_t diagnostics;
static audio_diagnostics_t deferred_report;
static bool deferred_valid;
static int64_t recording_started;

_Static_assert(sizeof(audio_diagnostics_t) == 36, "diagnostics packet layout");

/* 低优先级任务处理电源总线和蓝牙查询，采集及发送只投递快照。 */
static void report_task(void *arg)
{
    audio_diagnostics_t report;
    uint8_t phase;
    uint8_t reason;
    bool powered;

    for (;;)
    {
        xQueueReceive(diagnostics, &report, portMAX_DELAY);
        phase = report.phase;
        reason = report.reason;
        if (phase == THREAD_START && deferred_valid)
        {
            deferred_valid = thread_link_audio(&deferred_report, sizeof(deferred_report)) != ESP_OK;
        }
        powered = board_power_snapshot(&report.system_mv, &report.battery_mv);
        report.power = (powered ? 1 : 0) | (usb_serial_jtag_is_connected() ? 2 : 0);
        ble_mouse_link_stats(&report.rssi, &report.interval, &report.latency);
        report.tx_length = ble_mouse_tx_length();
        report.heap_free = heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 16;
        report.heap_largest = heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 16;
        report.heap_min = heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 16;
        if (phase == THREAD_START || phase == AUDIO_PROGRESS)
        {
            ble_mouse_sample_rssi();
        }
        if (thread_link_audio(&report, sizeof(report)) != ESP_OK && phase == THREAD_CANCEL && reason)
        {
            deferred_report = report;
            deferred_valid = true;
        }
    }
}

void thread_mic_diagnostics(uint8_t phase, uint8_t reason)
{
    audio_diagnostics_t report = {.magic = 0x31445241, .phase = phase, .reason = reason};

    report.slots = phase == THREAD_START ? 0 : capacity;
    report.frame_ms = FRAME_MS;
    if (!diagnostics)
    {
        diagnostics = xQueueCreate(3, sizeof(report));
        if (!diagnostics || xTaskCreate(report_task, "mic_diag", 2560, NULL, 2, NULL) != pdPASS)
        {
            if (diagnostics)
            {
                vQueueDelete(diagnostics);
                diagnostics = NULL;
            }

            return;
        }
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
    xQueueSend(diagnostics, &report, 0);
}

_Static_assert(sizeof(mic_packet_t) == 8 + SAMPLES / 2, "mic packet layout");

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
    int64_t deadline = started + capacity * FRAME_MS * 1000;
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
        if (status != ESP_ERR_TIMEOUT && status != ESP_FAIL && status != ESP_ERR_NO_MEM &&
            !(resumable && status == ESP_ERR_INVALID_STATE))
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
        if (status == ESP_ERR_TIMEOUT || status == ESP_ERR_INVALID_STATE)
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
            return status == ESP_ERR_INVALID_STATE ? THREAD_MIC_LINK_LOST : THREAD_MIC_BLE_BUSY;
        }
        vTaskDelay(pdMS_TO_TICKS(AUDIO_RETRY_DELAY_MS));
    }
}

/* 按连续确认号回收环形缓存。确认停滞时从最后确认位置续传，结束帧也需要确认。 */
static void transmit(void *arg)
{
    TaskHandle_t producer = (TaskHandle_t)arg;
    mic_packet_t end = {.id = recording_id};
    thread_mic_result_t outcome;
    uint16_t next = 0;
    uint16_t sent = 0;
    uint16_t ack = 0;
    uint16_t current;
    uint16_t total;
    int64_t last_progress = esp_timer_get_time();
    int64_t last_retry = last_progress;
    bool final;

    while (atomic_load(&result) == THREAD_MIC_OK && (!atomic_load(&stop) || atomic_load(&sending)))
    {
        final = atomic_load(&finished);
        total = atomic_load(&produced);
        current = resumable ? thread_link_audio_confirmed() : sent;
        if (current > sent)
        {
            atomic_store(&result, THREAD_MIC_LINK_LOST);
            break;
        }
        if (current > ack)
        {
            ack = current;
            atomic_store(&released, ack);
            last_progress = esp_timer_get_time();
            last_retry = last_progress;
            if (next < ack)
            {
                next = ack;
            }
        }
        if (final && ack == total + 1)
        {
            break;
        }
        if (ack < sent && esp_timer_get_time() - last_progress >= capacity * FRAME_MS * 1000)
        {
            atomic_store(&result, THREAD_MIC_BLE_BUSY);
            break;
        }
        if (ack < sent && esp_timer_get_time() - last_retry >= AUDIO_ACK_TIMEOUT_MS * 1000)
        {
            next = ack;
            last_retry = esp_timer_get_time();
        }
        if (next >= total + final)
        {
            ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(10));
            continue;
        }
        end.sequence = total;
        outcome = send_frame(next < total ? &audio_queue[next % capacity] : &end);
        if (outcome != THREAD_MIC_OK)
        {
            atomic_store(&result, outcome);
            break;
        }
        next++;
        if (next > sent)
        {
            if (sent == ack)
            {
                last_progress = esp_timer_get_time();
                last_retry = last_progress;
            }
            sent = next;
            if (sent <= total)
            {
                frames_sent = sent;
                if (sent % AUDIO_REPORT_FRAMES == 0)
                {
                    thread_mic_diagnostics(AUDIO_PROGRESS, THREAD_MIC_OK);
                }
            }
        }
    }
    atomic_store(&stop, true);
    while (!atomic_load(&finished))
    {
        ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(10));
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
    unsigned depth;
    TaskHandle_t sender = NULL;
    bool worker_started;

    worker_started = xTaskCreate(transmit, "mic_tx", 3072, xTaskGetCurrentTaskHandle(), 5, &sender) == pdPASS;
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
        depth = packet.sequence - atomic_load(&released);
        if (depth >= capacity)
        {
            outcome = THREAD_MIC_QUEUE_FULL;
            atomic_store(&queue_peak, capacity);
            break;
        }
        audio_queue[packet.sequence % capacity] = packet;
        atomic_store(&produced, packet.sequence + 1);
        xTaskNotifyGive(sender);
        depth++;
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
        if (outcome == THREAD_MIC_LIMIT)
        {
            atomic_store(&sending, true);
        }
        atomic_store(&finished, true);
        ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
    }
    if (outcome == THREAD_MIC_LIMIT && atomic_load(&result) == THREAD_MIC_OK)
    {
        atomic_store(&result, THREAD_MIC_LIMIT);
    }
    thread_link_audio_end();
    heap_caps_free(audio_queue);
    audio_queue = NULL;
    app_busy_release(APP_BUSY_VOICE);
    atomic_store(&running, false);
    vTaskDelete(NULL);
}

bool thread_mic_start(uint32_t id, bool resume)
{
    size_t available;
    size_t largest;
    size_t bytes;

    if (atomic_load(&running) || !board_microphone() || !thread_link_audio_ready())
    {
        return false;
    }
    if (FRAME_MS != 20 && !resume)
    {
        return false;
    }
    available = heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    largest = heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    bytes = AUDIO_QUEUE_FRAMES * sizeof(mic_packet_t);
    capacity = available >= bytes + AUDIO_RESERVE_BYTES && largest >= bytes ?
               AUDIO_QUEUE_FRAMES : AUDIO_QUEUE_MIN;
    audio_queue = heap_caps_malloc(capacity * sizeof(mic_packet_t), MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    if (!audio_queue && capacity > AUDIO_QUEUE_MIN)
    {
        capacity = AUDIO_QUEUE_MIN;
        audio_queue = heap_caps_malloc(capacity * sizeof(mic_packet_t), MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    }
    if (!audio_queue)
    {
        return false;
    }
    ESP_LOGI("thread_mic", "frames=%u heap=%u largest=%u", capacity, (unsigned)available, (unsigned)largest);
    atomic_store(&produced, 0);
    atomic_store(&released, 0);
    atomic_store(&finished, false);
    resumable = resume;
    thread_link_audio_begin(id);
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
        thread_link_audio_end();
        heap_caps_free(audio_queue);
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
