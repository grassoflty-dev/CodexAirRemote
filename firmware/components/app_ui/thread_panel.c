#include "thread_panel.h"
#include "ui_palette.h"
#include "app_ui.h"
#include "ble_mouse.h"
#include "thread_link.h"
#include "thread_mic.h"
#include <stdlib.h>
#include <string.h>

LV_FONT_DECLARE(ui_font_settings_zh_24);

enum
{
    ROW_TOP = 85,
    ROW_HEIGHT = 112,
    SCROLL_TOP = 190,
    SCROLL_HEIGHT = 78,
    SCROLL_WIDTH = 146,
    SCROLL_OFFSET = 84,
    VOICE_TOP = 300,
    VOICE_HEIGHT = 100,
    OPEN_HOLD_MS = 350,
    SWIPE = 54
};

static lv_obj_t *overlay;
static lv_obj_t *header;
static lv_obj_t *titles[THREAD_ROWS];
static thread_page_t visible;
static uint16_t page;
static bool detail;
static bool recording;
static bool finishing;
static bool limit_reached;
static uint16_t received_bytes;
static uint32_t last_fragment;
static thread_mic_result_t cancel_reason;
static bool return_after_cancel;
static lv_obj_t *buttons[2];
static lv_obj_t *scroll_buttons[2];
static uint32_t refreshed;
static uint8_t pending;
static uint32_t started;
static lv_point_t start;
static uint32_t pressed_at;
static bool tracking;
static bool closing;
static bool open_after_page;
static int8_t queued_step;
static lv_obj_t *meter;
static uint32_t recording_started;
static uint32_t elapsed_seconds;

/* LVGL 小字库每个字形宽度上限为 255，标题按左右两半作为一对 1 bpp 字形。 */
static const lv_font_fmt_txt_glyph_dsc_t glyphs[] =
{
    {0},
    {.bitmap_index = 0 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48},
    {.bitmap_index = 1 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48},
    {.bitmap_index = 2 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48},
    {.bitmap_index = 3 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48},
    {.bitmap_index = 4 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48},
    {.bitmap_index = 5 * THREAD_HALF_BYTES, .adv_w = 200 * 16, .box_w = 200, .box_h = 48}
};

static const lv_font_fmt_txt_cmap_t cmap =
{
    .range_start = '1', .range_length = 6, .glyph_id_start = 1,
    .type = LV_FONT_FMT_TXT_CMAP_FORMAT0_TINY
};

static const lv_font_fmt_txt_dsc_t bitmap_font =
{
    .glyph_bitmap = visible.bitmap, .glyph_dsc = glyphs, .cmaps = &cmap, .cmap_num = 1, .bpp = 1
};

static const lv_font_t title_font =
{
    .get_glyph_dsc = lv_font_get_glyph_dsc_fmt_txt, .get_glyph_bitmap = lv_font_get_bitmap_fmt_txt,
    .line_height = 48, .dsc = &bitmap_font
};

static char title_keys[THREAD_ROWS][3] = {"12", "34", "56"};

bool thread_panel_opened(void)
{
    return overlay != NULL;
}

void thread_panel_close(void)
{
    if (overlay)
    {
        thread_mic_stop(false);
        thread_link_request(recording || pending == THREAD_START ? THREAD_CANCEL : 0, page, 0);
        recording = false;
        finishing = false;
        lv_obj_delete(overlay);
        overlay = NULL;
        tracking = false;
        pending = 0;
        open_after_page = false;
        app_ui_note_activity();
    }
}

static void show_detail(bool enabled)
{
    detail = enabled;
    lv_obj_set_hidden(titles[0], detail || !(visible.flags & THREAD_PREV));
    lv_obj_set_hidden(titles[2], detail || !(visible.flags & THREAD_NEXT));
    lv_obj_align(titles[1], LV_ALIGN_TOP_MID, 0, detail ? 85 : 197);
    lv_obj_set_hidden(scroll_buttons[0], !detail || recording);
    lv_obj_set_hidden(scroll_buttons[1], !detail || recording);
    lv_obj_set_hidden(buttons[0], !detail);
    lv_obj_set_hidden(buttons[1], !detail || !recording);
    lv_obj_align(buttons[0], LV_ALIGN_TOP_MID, recording ? -108 : 0, VOICE_TOP);
    lv_obj_set_hidden(meter, !recording);
    lv_label_set_text_static(buttons[0], recording ? "发送" : "语音输入");
    lv_label_set_text_static(header, detail ? "会话" : "会话列表");
}

static void request_with_reason(uint8_t command, thread_mic_result_t reason)
{
    app_ui_note_activity();
    if (command == THREAD_SEND && recording)
    {
        finishing = true;
        thread_mic_stop(true);
        lv_label_set_text_static(header, "正在上传录音");

        return;
    }
    if (command == THREAD_CANCEL)
    {
        thread_mic_stop(false);
        recording = false;
        lv_obj_set_hidden(buttons[1], true);
    }
    pending = command;
    started = lv_tick_get();
    if (command == THREAD_REFRESH)
    {
        visible.count = 0;
        for (int i = 0; i < THREAD_ROWS; i++)
        {
            lv_obj_set_hidden(titles[i], true);
        }
        lv_label_set_text_static(header, "正在加载会话");
    }
    else if (command == THREAD_OPEN)
    {
        show_detail(true);
        lv_obj_set_hidden(buttons[0], true);
        lv_obj_set_hidden(scroll_buttons[0], true);
        lv_obj_set_hidden(scroll_buttons[1], true);
        lv_label_set_text_static(header, "正在打开会话");
    }
    else if (command == THREAD_START)
    {
        lv_label_set_text_static(header, "正在启动录音");
    }
    else if (command == THREAD_SEND || command == THREAD_CANCEL)
    {
        lv_obj_set_hidden(meter, true);
        lv_label_set_text_static(header, command == THREAD_SEND ? "正在上传录音" : "正在取消");
    }
    if (command == THREAD_START || command == THREAD_SEND || command == THREAD_CANCEL)
    {
        thread_mic_diagnostics(command, reason);
    }
    cancel_reason = reason;
    received_bytes = 0;
    last_fragment = started;
    if (command == THREAD_REFRESH || command == THREAD_STATUS)
    {
        thread_link_request(command, page, THREAD_PAGE_COMPRESSION |
                            (command == THREAD_STATUS ? THREAD_EXTENDED : 0));
    }
    else
    {
        thread_link_request(command, page, command == THREAD_SEND || command == THREAD_START ?
                            THREAD_EXTENDED : (uint8_t)reason);
    }
}

static void request(uint8_t command)
{
    request_with_reason(command, THREAD_MIC_OK);
}

/* 先把相邻标题移到中央，桥接端只需补齐新露出的一行。 */
static void move_selection(int direction)
{
    uint8_t step;
    bool cached;

    queued_step = 0;
    if (direction < 0 && page && (visible.flags & THREAD_PREV))
    {
        page--;
        step = THREAD_STEP_PREV;
    }
    else if (direction > 0 && page < UINT16_MAX && (visible.flags & THREAD_NEXT))
    {
        page++;
        step = THREAD_STEP_NEXT;
    }
    else
    {
        return;
    }
    cached = thread_link_shift(&visible, page, step);
    app_ui_note_activity();
    show_detail(false);
    if (!cached)
    {
        lv_label_set_text_static(header, "正在加载会话");
    }
    for (int i = 0; i < THREAD_ROWS; i++)
    {
        lv_obj_invalidate(titles[i]);
    }
    pending = THREAD_PAGE;
    started = lv_tick_get();
    received_bytes = 0;
    last_fragment = started;
    thread_link_request(THREAD_PAGE, page, step | THREAD_PAGE_COMPRESSION | (cached ? THREAD_EXTENDED : 0));
}

static void back(void)
{
    if (recording)
    {
        return_after_cancel = true;
        request(THREAD_CANCEL);
    }
    else if (detail)
    {
        show_detail(false);
    }
    else
    {
        closing = true;
    }
}

static void touch(lv_event_t *event)
{
    lv_event_code_t code = lv_event_get_code(event);
    lv_point_t end;
    int dx;
    int dy;

    if (code == LV_EVENT_PRESSED)
    {
        lv_indev_get_point(lv_indev_active(), &start);
        pressed_at = lv_tick_get();
        tracking = true;
    }
    else if (code == LV_EVENT_PRESS_LOST)
    {
        tracking = false;
    }
    else if (code == LV_EVENT_RELEASED && tracking)
    {
        tracking = false;
        lv_indev_get_point(lv_indev_active(), &end);
        dx = end.x - start.x;
        dy = end.y - start.y;
        if (pending == THREAD_PAGE)
        {
            if (lv_tick_elaps(pressed_at) >= OPEN_HOLD_MS && abs(dx) < 20 && abs(dy) < 20 &&
                start.y >= ROW_TOP + ROW_HEIGHT && start.y < ROW_TOP + 2 * ROW_HEIGHT)
            {
                open_after_page = true;
            }
            else if (!open_after_page && abs(dy) >= SWIPE && abs(dy) > abs(dx))
            {
                queued_step = dy < 0 ? 1 : -1;
                if ((queued_step < 0 && (visible.flags & THREAD_PREV)) ||
                    (queued_step > 0 && (visible.flags & THREAD_NEXT)))
                {
                    move_selection(queued_step);
                }
            }

            return;
        }
        if (finishing || (pending && pending != THREAD_STATUS))
        {
            return;
        }
        if ((start.y >= 418 && dy < -SWIPE) || (start.y < ROW_TOP && start.x < 90 && abs(dy) < 20) ||
            (dx > SWIPE && abs(dx) > abs(dy)))
        {
            back();
        }
        else if (!detail && start.y < ROW_TOP && start.x > 390 && abs(dy) < 20)
        {
            page = 0;
            request(THREAD_REFRESH);
        }
        else if (visible.count && !detail && abs(dy) >= SWIPE && abs(dy) > abs(dx))
        {
            move_selection(dy < 0 ? 1 : -1);
        }
        else if (visible.count && abs(dx) < 20 && abs(dy) < 20)
        {
            if (detail && !recording && start.y >= SCROLL_TOP && start.y < SCROLL_TOP + SCROLL_HEIGHT)
            {
                int offset = start.x - 240;

                if (abs(abs(offset) - SCROLL_OFFSET) <= SCROLL_WIDTH / 2)
                {
                    request(offset < 0 ? THREAD_SCROLL_UP : THREAD_SCROLL_DOWN);
                }
            }
            else if (detail && start.y >= VOICE_TOP && start.y < VOICE_TOP + VOICE_HEIGHT &&
                     start.x >= 35 && start.x < 445)
            {
                if (recording && start.x >= 251)
                {
                    request(THREAD_CANCEL);
                }
                else if (recording ? start.x < 229 : start.x >= 143 && start.x < 337)
                {
                    request(recording ? THREAD_SEND : THREAD_START);
                }
            }
            else if (!detail && start.y >= ROW_TOP && start.y < 418)
            {
                int row = (start.y - ROW_TOP) / ROW_HEIGHT;

                if (row == 1)
                {
                    if (lv_tick_elaps(pressed_at) >= OPEN_HOLD_MS)
                    {
                        request(THREAD_OPEN);
                    }
                }
                else
                {
                    move_selection(row - 1);
                }
            }
        }
    }
}

static lv_obj_t *label(const char *text, int x)
{
    lv_obj_t *item = lv_label_create(overlay);

    lv_label_set_text_static(item, text);
    lv_obj_set_style_text_color(item, lv_color_hex(UI_TEXT), 0);
    lv_obj_set_style_text_font(item, x ? &lv_font_montserrat_20 : &ui_font_settings_zh_24, 0);
    lv_obj_align(item, LV_ALIGN_TOP_MID, x, 24);
    lv_obj_set_clickable(item, false);

    return item;
}

bool thread_panel_show(lv_obj_t *screen)
{
    lv_mem_monitor_t memory;

    lv_mem_monitor(&memory);
    if (memory.free_size < 8000 || memory.free_biggest_size < 2048)
    {
        return false;
    }
    overlay = lv_obj_create(screen);
    lv_obj_remove_style_all(overlay);
    lv_obj_set_size(overlay, 480, 480);
    lv_obj_set_style_bg_color(overlay, lv_color_hex(UI_BG), 0);
    lv_obj_set_style_bg_opa(overlay, LV_OPA_COVER, 0);
    lv_obj_set_scrollable(overlay, false);
    lv_obj_set_clickable(overlay, true);
    lv_obj_set_press_lock(overlay, true);
    lv_obj_add_event_cb(overlay, touch, LV_EVENT_ALL, NULL);
    label(LV_SYMBOL_LEFT, -199);
    label(LV_SYMBOL_REFRESH, 199);
    header = label("会话列表", 0);
    for (int i = 0; i < THREAD_ROWS; i++)
    {
        titles[i] = label(title_keys[i], 0);
        lv_obj_set_style_text_font(titles[i], &title_font, 0);
        lv_obj_set_style_bg_opa(titles[i], LV_OPA_COVER, 0);
        lv_obj_set_style_pad_all(titles[i], 16, 0);
        lv_obj_set_style_text_color(titles[i], lv_color_hex(i == 1 ? UI_TEXT : UI_MUTED), 0);
        lv_obj_set_style_bg_color(titles[i], lv_color_hex(i == 1 ? UI_SELECTED : UI_SURFACE), 0);
        lv_obj_align(titles[i], LV_ALIGN_TOP_MID, 0, ROW_TOP + i * ROW_HEIGHT);
    }
    for (int i = 0; i < 2; i++)
    {
        scroll_buttons[i] = label(i ? LV_SYMBOL_DOWN : LV_SYMBOL_UP, 0);
        lv_obj_set_size(scroll_buttons[i], SCROLL_WIDTH, SCROLL_HEIGHT);
        lv_obj_set_style_text_font(scroll_buttons[i], &lv_font_montserrat_28, 0);
        lv_obj_set_style_text_align(scroll_buttons[i], LV_TEXT_ALIGN_CENTER, 0);
        lv_obj_set_style_pad_top(scroll_buttons[i], (SCROLL_HEIGHT - 28) / 2, 0);
        lv_obj_set_style_bg_opa(scroll_buttons[i], LV_OPA_COVER, 0);
        lv_obj_set_style_bg_color(scroll_buttons[i], lv_color_hex(UI_SURFACE), 0);
        lv_obj_align(scroll_buttons[i], LV_ALIGN_TOP_MID, i ? SCROLL_OFFSET : -SCROLL_OFFSET, SCROLL_TOP);
        lv_obj_set_hidden(scroll_buttons[i], true);
        buttons[i] = label(i ? "取消" : "语音输入", 0);
        lv_obj_set_size(buttons[i], 194, VOICE_HEIGHT);
        lv_obj_set_style_text_align(buttons[i], LV_TEXT_ALIGN_CENTER, 0);
        lv_obj_set_style_pad_top(buttons[i], (VOICE_HEIGHT - 24) / 2, 0);
        lv_obj_set_style_bg_opa(buttons[i], LV_OPA_COVER, 0);
        lv_obj_set_style_bg_color(buttons[i], lv_color_hex(i ? UI_CANCEL : UI_ACTIVE), 0);
        lv_obj_align(buttons[i], LV_ALIGN_TOP_MID, i ? 108 : -108, VOICE_TOP);
        lv_obj_set_hidden(buttons[i], true);
    }
    meter = lv_bar_create(overlay);
    lv_obj_set_size(meter, 260, 10);
    lv_obj_align(meter, LV_ALIGN_TOP_MID, 0, 238);
    lv_obj_set_style_bg_color(meter, lv_color_hex(UI_PRESSED), LV_PART_MAIN);
    lv_obj_set_style_bg_color(meter, lv_color_hex(UI_CONNECTED), LV_PART_INDICATOR);
    lv_obj_set_clickable(meter, false);
    lv_obj_set_hidden(meter, true);
    detail = false;
    recording = false;
    open_after_page = false;
    return_after_cancel = false;
    closing = false;
    page = 0;
    request(THREAD_REFRESH);

    return true;
}

/* 单行补齐失败时清除未完成的列表，防止误选旧标题。 */
static void restore_list_after_error(uint8_t command)
{
    show_detail(false);
    if (command == THREAD_PAGE)
    {
        visible.count = 0;
        for (int i = 0; i < THREAD_ROWS; i++)
        {
            lv_obj_set_hidden(titles[i], true);
        }
    }
}

void thread_panel_tick(void)
{
    uint8_t command;
    uint32_t seconds;

    if (overlay && closing)
    {
        thread_panel_close();
        return;
    }
    if (overlay && recording && !pending && !finishing && thread_mic_running())
    {
        seconds = lv_tick_elaps(recording_started) / 1000;
        if (elapsed_seconds != seconds)
        {
            elapsed_seconds = seconds;
            lv_label_set_text_fmt(header, "录音中 %02u:%02u", (unsigned)(seconds / 60), (unsigned)(seconds % 60));
        }
        lv_bar_set_value(meter, thread_mic_level(), LV_ANIM_OFF);
    }
    if (overlay && recording && !pending && !thread_mic_running())
    {
        thread_mic_result_t outcome = thread_mic_result();

        if (outcome == THREAD_MIC_LIMIT && !finishing)
        {
            if (!limit_reached)
            {
                limit_reached = true;
                lv_obj_set_hidden(meter, true);
                lv_label_set_text_static(header, "录音已结束");
                app_ui_note_activity();
            }

            return;
        }
        if (finishing && (outcome == THREAD_MIC_OK || outcome == THREAD_MIC_LIMIT))
        {
            finishing = false;
            recording = false;
            request(THREAD_SEND);
        }
        else
        {
            finishing = false;
            recording = false;
            request_with_reason(THREAD_CANCEL, outcome);
        }
    }
    if (overlay && !detail && !pending && visible.count && !recording && lv_tick_elaps(refreshed) >= 15000)
    {
        request(THREAD_STATUS);
    }
    if (!overlay || !pending)
    {
        return;
    }
    if (pending == THREAD_SEND)
    {
        uint8_t stage = thread_link_take_progress();

        app_ui_note_activity();
        if (stage == THREAD_PROGRESS_DICTATION)
        {
            lv_label_set_text_static(header, "桌面语音输入");
        }
        else if (stage == THREAD_PROGRESS_CONFIRM)
        {
            lv_label_set_text_static(header, "正在确认发送");
        }
    }
    if (pending == THREAD_REFRESH || pending == THREAD_PAGE || pending == THREAD_STATUS)
    {
        uint16_t bytes = thread_link_received();

        if (bytes > received_bytes)
        {
            received_bytes = bytes;
            last_fragment = lv_tick_get();
        }
    }
    if (!ble_mouse_connected() || lv_tick_elaps(started) > (pending == THREAD_SEND ? 90000 : 45000) ||
        (pending != THREAD_SEND && lv_tick_elaps(last_fragment) > 12000))
    {
        if (pending == THREAD_START || pending == THREAD_CANCEL || pending == THREAD_SEND)
        {
            thread_mic_stop(false);
            recording = false;
            show_detail(true);
        }
        if (pending == THREAD_PAGE || pending == THREAD_OPEN)
        {
            restore_list_after_error(pending);
        }
        open_after_page = false;
        refreshed = lv_tick_get();
        command = pending;
        thread_link_request(pending == THREAD_START ? THREAD_CANCEL : 0, page, 0);
        pending = 0;
        lv_label_set_text_static(header, command == THREAD_SEND ? "请查看电脑确认" : "请检查电脑桥接");
        return;
    }
    if (!thread_link_take(&visible))
    {
        return;
    }
    command = pending;
    pending = 0;
    refreshed = lv_tick_get();
    if (visible.flags & THREAD_STALE)
    {
        page = 0;
        open_after_page = false;
        show_detail(false);
        request(THREAD_REFRESH);
    }
    else if (visible.flags & THREAD_ERROR)
    {
        return_after_cancel = false;
        open_after_page = false;
        if (command == THREAD_OPEN || command == THREAD_PAGE)
        {
            restore_list_after_error(command);
        }
        if (command == THREAD_START || command == THREAD_SEND || command == THREAD_CANCEL)
        {
            recording = false;
            show_detail(true);
        }
        lv_label_set_text_static(header, "请检查桌面端");
    }
    else if (command == THREAD_OPEN)
    {
        show_detail(true);
    }
    else if (command == THREAD_SCROLL_UP || command == THREAD_SCROLL_DOWN)
    {
        lv_label_set_text_static(header, "会话");
    }
    else if (command >= THREAD_START && command <= THREAD_CANCEL)
    {
        recording = (visible.flags & THREAD_RECORDING) != 0;
        if (recording && !thread_mic_start(thread_link_id(), (visible.flags & THREAD_RESUME) != 0))
        {
            recording = false;
            request_with_reason(THREAD_CANCEL, THREAD_MIC_START_ERROR);
            lv_label_set_text_static(header, "麦克风不可用");

            return;
        }
        show_detail(!return_after_cancel);
        if (recording)
        {
            limit_reached = false;
            recording_started = lv_tick_get();
            elapsed_seconds = 0;
            lv_bar_set_value(meter, 0, LV_ANIM_OFF);
            lv_label_set_text_static(header, "录音中 00:00");
        }
        else if (!return_after_cancel)
        {
            if (visible.flags & THREAD_UNCONFIRMED)
            {
                lv_label_set_text_static(header, "请查看电脑确认");
            }
            else if (command == THREAD_CANCEL && cancel_reason != THREAD_MIC_OK)
            {
                const char *message = "蓝牙忙，录音已取消";

                if (cancel_reason == THREAD_MIC_READ_ERROR || cancel_reason == THREAD_MIC_START_ERROR)
                {
                    message = "麦克风不可用";
                }
                else if (cancel_reason == THREAD_MIC_LINK_LOST)
                {
                    message = "请连接蓝牙";
                }
                lv_label_set_text_static(header, message);
            }
            else
            {
                lv_label_set_text_static(header, command == THREAD_SEND ? "已发送" : "已取消");
            }
        }
        return_after_cancel = false;
    }
    else if (!visible.count)
    {
        lv_label_set_text_static(header, "暂无会话");
    }
    else
    {
        lv_obj_set_hidden(titles[1], false);
        lv_obj_set_hidden(titles[0], detail || !(visible.flags & THREAD_PREV));
        lv_obj_set_hidden(titles[2], detail || !(visible.flags & THREAD_NEXT));
        if (command != THREAD_STATUS)
        {
            show_detail(false);
        }
        for (int i = 0; i < THREAD_ROWS; i++)
        {
            lv_obj_invalidate(titles[i]);
        }
        if (command == THREAD_PAGE && open_after_page)
        {
            open_after_page = false;
            request(THREAD_OPEN);
        }
        else if (command == THREAD_PAGE && queued_step)
        {
            move_selection(queued_step);
        }
    }
}
