#pragma once

#include "esp_err.h"

esp_err_t provision_start(void);
void provision_report_board(unsigned readiness);
