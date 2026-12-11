#include "esp_err.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"

#include "ble.h"

#define BLE_DEVICE_NAME "Smart_Ambulance"
static const char *const tag = "smart_ambulance_ble";

void ble_store_config_init(void);

static void host_task(void *parameter)
{
    (void)parameter;
    nimble_port_run();
    nimble_port_freertos_deinit();
}

void ble_init(void)
{
    esp_err_t result = nvs_flash_init();
    if (result == ESP_ERR_NVS_NO_FREE_PAGES || result == ESP_ERR_NVS_NEW_VERSION_FOUND)
    {
        ESP_ERROR_CHECK(nvs_flash_erase());
        result = nvs_flash_init();
    }
    if (result != ESP_OK)
    {
        ESP_LOGE(tag, "NVS initialisation failed: %s", esp_err_to_name(result));
        return;
    }
    result = nimble_port_init();
    if (result != ESP_OK)
    {
        ESP_LOGE(tag, "NimBLE initialisation failed: %s", esp_err_to_name(result));
        return;
    }
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_NO_INPUT_OUTPUT;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_sc = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC;
    ble_store_config_init();

    if (ble_svc_gap_device_name_set(BLE_DEVICE_NAME) != 0 ||
        ble_gatt_init() != 0)
    {
        ESP_LOGE(tag, "Could not initialise GATT database");
        return;
    }
    smart_ble_gap_init();
    nimble_port_freertos_init(host_task);
}

bool ble_is_connected(void) { return ble_gap_connection_handle() != BLE_HS_CONN_HANDLE_NONE; }
bool ble_is_encrypted(void) { return ble_gap_is_encrypted(); }
bool ble_notifications_enabled(void)
{
    return ble_is_connected() && ble_gap_is_live_subscribed() && ble_gap_is_stream_enabled();
}

int ble_publish_vitals(const ble_vitals_t *reading)
{
    if (reading == NULL)
        return BLE_HS_EINVAL;
    if (!ble_is_connected())
        return BLE_HS_ENOTCONN;
    if (!ble_notifications_enabled())
        return BLE_HS_EAGAIN;
    int result = ble_gatt_publish_reading(reading);
    if (result != 0)
        ESP_LOGE(tag, "Could not publish telemetry (result=%d)", result);
    return result;
}
