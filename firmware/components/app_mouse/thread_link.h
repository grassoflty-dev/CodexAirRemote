#pragma once

#include "esp_err.h"
#include "esp_gatts_api.h"
#include <stdbool.h>
#include <stdint.h>

enum
{
    THREAD_ROWS = 3,
    THREAD_STEP_PREV = 1,
    THREAD_STEP_NEXT = 2,
    THREAD_HALF_BYTES = 200 * 48 / 8,
    THREAD_BITMAP_BYTES = THREAD_ROWS * 2 * THREAD_HALF_BYTES,
    THREAD_REFRESH = 1,
    THREAD_PAGE = 2,
    THREAD_OPEN = 3,
    THREAD_START = 4,
    THREAD_SEND = 5,
    THREAD_CANCEL = 6,
    THREAD_STATUS = 7,
    THREAD_SCROLL_UP = 8,
    THREAD_SCROLL_DOWN = 9,
    THREAD_PREV = 1,
    THREAD_NEXT = 2,
    THREAD_ERROR = 4,
    THREAD_STALE = 8,
    THREAD_RECORDING = 16,
    THREAD_RESUME = 32,
    THREAD_UNCHANGED = 32,
    THREAD_UNCONFIRMED = 64,
    THREAD_PAGE_COMPRESSION = 64,
    THREAD_PACKED_COUNT = 128,
    THREAD_EXTENDED = 128,
    THREAD_PROGRESS_DICTATION = 128,
    THREAD_PROGRESS_CONFIRM = 129
};

typedef struct
{
    uint32_t id;
    uint16_t page;
    uint8_t command;
    uint8_t row;
} thread_request_t;

typedef struct
{
    uint8_t count;
    uint8_t flags;
    uint8_t bitmap[THREAD_BITMAP_BYTES];
} thread_page_t;

bool thread_link_audio_ready(void);
void thread_link_audio_begin(uint32_t id);
uint16_t thread_link_audio_confirmed(void);
void thread_link_audio_end(void);
esp_err_t thread_link_audio(void *data, uint16_t length);
uint32_t thread_link_id(void);
void thread_link_init(void);
bool thread_link_event(esp_gatts_cb_event_t event, esp_gatt_if_t interface, esp_ble_gatts_cb_param_t *param);
void thread_link_request(uint8_t command, uint16_t page, uint8_t row);
bool thread_link_take(thread_page_t *page);
bool thread_link_shift(thread_page_t *page, uint16_t index, uint8_t step);
uint8_t thread_link_take_progress(void);
uint16_t thread_link_received(void);
