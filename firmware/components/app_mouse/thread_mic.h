#pragma once

#include <stdbool.h>
#include <stdint.h>

bool thread_mic_start(uint32_t id);
void thread_mic_stop(bool send);
bool thread_mic_running(void);
bool thread_mic_failed(void);
