#pragma once

#include "lvgl.h"

bool thread_panel_opened(void);
bool thread_panel_show(lv_obj_t *screen);
void thread_panel_close(void);
void thread_panel_tick(void);
