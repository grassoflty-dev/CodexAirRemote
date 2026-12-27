#pragma once

#include <stdbool.h>
#include <stdint.h>

/* 取消请求的 row 字段，0 表示用户操作，其他值标识录音中止原因。 */
typedef enum
{
    THREAD_MIC_OK = 0,
    THREAD_MIC_READ_ERROR = 1,
    THREAD_MIC_BLE_BUSY = 2,
    THREAD_MIC_LINK_LOST = 3,
    THREAD_MIC_LIMIT = 4,
    THREAD_MIC_START_ERROR = 5,
    THREAD_MIC_QUEUE_FULL = 6
} thread_mic_result_t;

void thread_mic_diagnostics(uint8_t phase, uint8_t reason);
bool thread_mic_start(uint32_t id, bool resume);
void thread_mic_stop(bool send);
uint8_t thread_mic_level(void);
bool thread_mic_running(void);
thread_mic_result_t thread_mic_result(void);
