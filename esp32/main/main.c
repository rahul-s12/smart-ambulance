#include "ble.h"
#include "health_monitor.h"
#include "oled_display.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <math.h>

static void sensor_task(void *argument)
{
    (void)argument;
    health_monitor_init();
    uint16_t sequence = 0;
    int64_t last_publish_ms = 0;
    int64_t last_display_ms = 0;
    int64_t last_display_retry_ms = -5000;
    for (;;) {
        health_monitor_update();
        int64_t now_ms = esp_timer_get_time() / 1000;
        if (!oled_display_is_ready() && now_ms - last_display_retry_ms >= 5000) {
            last_display_retry_ms = now_ms;
            i2c_master_bus_handle_t bus = health_monitor_i2c_bus();
            if (bus != NULL) (void)oled_display_init(bus);
        }
        if (oled_display_is_ready() && now_ms - last_display_ms >= 1000) {
            last_display_ms = now_ms;
            const health_vitals_t display_vitals = health_monitor_get_vitals();
            oled_display_show_vitals(&display_vitals);
        }
        if (now_ms - last_publish_ms >= 1000) {
            last_publish_ms = now_ms;
            const health_vitals_t sensor = health_monitor_get_vitals();
            ble_vitals_t reading = { .timestamp_ms = (uint32_t)now_ms, .sequence = sequence++ };
            if (sensor.heart_rate_valid && isfinite(sensor.heart_rate_bpm) && sensor.heart_rate_bpm >= 1 && sensor.heart_rate_bpm <= 255) {
                reading.heart_rate_bpm = (uint8_t)lroundf(sensor.heart_rate_bpm);
                reading.valid_flags |= BLE_VITAL_VALID_HEART_RATE;
            }
            if (sensor.spo2_valid && isfinite(sensor.spo2_percent) && sensor.spo2_percent >= 0 && sensor.spo2_percent <= 100) {
                reading.spo2_percent = (uint8_t)lroundf(sensor.spo2_percent);
                reading.valid_flags |= BLE_VITAL_VALID_SPO2;
            }
            if (sensor.temperature_valid && isfinite(sensor.temperature_c) && sensor.temperature_c >= -55 && sensor.temperature_c <= 125) {
                reading.temperature_centi_c = (int16_t)lroundf(sensor.temperature_c * 100);
                reading.valid_flags |= BLE_VITAL_VALID_TEMPERATURE;
            }
            if (reading.valid_flags != 0) (void)ble_publish_vitals(&reading);
        }
        vTaskDelay(pdMS_TO_TICKS(10));
    }
}

void app_main(void)
{
    ble_init();
    if (xTaskCreate(sensor_task, "sensor_monitor", 4096, NULL, tskIDLE_PRIORITY + 1, NULL) != pdPASS) {
        ESP_LOGE("sensor_monitor", "Could not start sensor task");
    }
}
