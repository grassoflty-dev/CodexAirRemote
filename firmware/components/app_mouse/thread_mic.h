#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <stdint.h>

bool thread_mic_start(uint32_t id);
void thread_mic_stop(bool send);
uint8_t thread_mic_level(void);
bool thread_mic_running(void);
bool thread_mic_failed(void);
