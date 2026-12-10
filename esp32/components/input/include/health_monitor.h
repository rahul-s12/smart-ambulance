#pragma once
#include <stdbool.h>
#include "driver/i2c_master.h"

typedef struct
{
    float heart_rate_bpm, spo2_percent, temperature_c;
    bool finger_present, max30102_ready, ds18b20_ready;
    bool heart_rate_valid, spo2_valid, temperature_valid;
} health_vitals_t;

bool health_monitor_init(void);
void health_monitor_update(void);
health_vitals_t health_monitor_get_vitals(void);
i2c_master_bus_handle_t health_monitor_i2c_bus(void);