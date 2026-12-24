idf_component_register(
    SRCS "app_ui.c" "thread_panel.c" "settings_panel.c" "fonts/ui_font_standby_160.c" "fonts/standby_glyphs.c"
         "fonts/ui_font_settings_zh_24.c"
    INCLUDE_DIRS "." "fonts"
    REQUIRES bsp_board app_mouse app_busy app_key rtc_board lvgl__lvgl espressif__esp_lvgl_adapter
)
