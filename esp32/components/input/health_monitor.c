#include "health_monitor.h"

#include <stdint.h>

#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_err.h"
#include "esp_log.h"
#include "esp_rom_sys.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#define I2C_PORT I2C_NUM_0
#define I2C_SDA_GPIO GPIO_NUM_6
#define I2C_SCL_GPIO GPIO_NUM_7
#define I2C_FREQUENCY_HZ 100000
#define MAX30102_ADDRESS 0x57
#define DS18B20_GPIO GPIO_NUM_2
#define FINGER_THRESHOLD 20000U
#define REPORT_INTERVAL_MS 1000
#define TEMP_REQUEST_INTERVAL_MS 1500
#define TEMP_CONVERSION_MS 800
#define SENSOR_RETRY_INTERVAL_MS 2000
#define HR_FILTER_SIZE 4
#define BPM_BUFFER_SIZE 5
#define SPO2_WINDOW_SIZE 25

#define REG_FIFO_WR_PTR 0x04
#define REG_FIFO_DATA 0x07
#define REG_FIFO_CONFIG 0x08
#define REG_MODE_CONFIG 0x09
#define REG_SPO2_CONFIG 0x0A
#define REG_LED1_PA 0x0C
#define REG_LED2_PA 0x0D

static const char *TAG = "HEALTH";
static i2c_master_bus_handle_t s_i2c_bus;
static i2c_master_dev_handle_t s_max30102;
static bool s_i2c_initialized;
static health_vitals_t s_vitals;
static int64_t s_last_heart_ms, s_last_spo2_ms, s_last_temperature_ms;
static bool s_temperature_pending;
static int64_t s_temperature_requested_ms;
static int64_t s_last_temperature_request_ms;
static int64_t s_last_retry_ms;
static int64_t s_last_report_ms;

static uint32_t s_ir_filter[HR_FILTER_SIZE];
static size_t s_ir_filter_index, s_ir_filter_count;
static float s_baseline, s_pulse_1, s_pulse_2;
static uint32_t s_last_peak_ms;
static float s_bpm_buffer[BPM_BUFFER_SIZE];
static size_t s_bpm_index, s_bpm_count;
static uint32_t s_red_samples[SPO2_WINDOW_SIZE], s_ir_samples[SPO2_WINDOW_SIZE];
static size_t s_spo2_index, s_spo2_count;

static int64_t now_ms(void)
{
    return esp_timer_get_time() / 1000;
}

static esp_err_t max_write(uint8_t reg, uint8_t value)
{
    const uint8_t data[] = {reg, value};
    return i2c_master_transmit(s_max30102, data, sizeof(data), 100);
}

static esp_err_t max_read(uint8_t reg, uint8_t *data, size_t length)
{
    return i2c_master_transmit_receive(s_max30102, &reg, 1, data, length, 100);
}

static void clear_pulse_state(void)
{
    s_ir_filter_index = s_ir_filter_count = 0;
    s_baseline = s_pulse_1 = s_pulse_2 = 0.0f;
    s_last_peak_ms = 0;
    s_bpm_index = s_bpm_count = 0;
    s_spo2_index = s_spo2_count = 0;
    s_last_heart_ms = s_last_spo2_ms = 0;
    s_vitals.heart_rate_bpm = 0.0f;
    s_vitals.spo2_percent = 0.0f;
}

static bool init_i2c(void)
{
    if (s_i2c_initialized)
        return true;

    i2c_master_bus_config_t bus_config = {
        .i2c_port = I2C_PORT,
        .sda_io_num = I2C_SDA_GPIO,
        .scl_io_num = I2C_SCL_GPIO,
        .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = 1,
    };
    esp_err_t err = i2c_new_master_bus(&bus_config, &s_i2c_bus);
    if (err != ESP_OK)
    {
        ESP_LOGE(TAG, "I2C bus setup failed: %s", esp_err_to_name(err));
        return false;
    }
    i2c_device_config_t device_config = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7,
        .device_address = MAX30102_ADDRESS,
        .scl_speed_hz = I2C_FREQUENCY_HZ,
    };
    err = i2c_master_bus_add_device(s_i2c_bus, &device_config, &s_max30102);
    if (err != ESP_OK)
    {
        ESP_LOGE(TAG, "MAX30102 device setup failed: %s", esp_err_to_name(err));
        return false;
    }
    s_i2c_initialized = true;
    return true;
}

static bool init_max30102(void)
{
    if (!init_i2c())
        return false;
    esp_err_t err = max_write(REG_MODE_CONFIG, 0x40); /* reset */
    if (err != ESP_OK)
    {
        ESP_LOGW(TAG, "MAX30102 not found: %s", esp_err_to_name(err));
        return false;
    }
    vTaskDelay(pdMS_TO_TICKS(10));

    /* Matches health_monitoring.ino: average=4, red+IR, 100 Hz, 411 us, 4096 nA. */
    err = max_write(REG_FIFO_WR_PTR, 0x00);
    if (err == ESP_OK)
        err = max_write(REG_FIFO_WR_PTR + 1, 0x00);
    if (err == ESP_OK)
        err = max_write(REG_FIFO_WR_PTR + 2, 0x00);
    if (err == ESP_OK)
        err = max_write(REG_FIFO_CONFIG, 0x5F);
    if (err == ESP_OK)
        err = max_write(REG_MODE_CONFIG, 0x03);
    if (err == ESP_OK)
        err = max_write(REG_SPO2_CONFIG, 0x27);
    if (err == ESP_OK)
        err = max_write(REG_LED1_PA, 0x1F);
    if (err == ESP_OK)
        err = max_write(REG_LED2_PA, 0x1F);
    if (err != ESP_OK)
    {
        ESP_LOGW(TAG, "MAX30102 configuration failed: %s", esp_err_to_name(err));
        return false;
    }
    s_vitals.max30102_ready = true;
    ESP_LOGI(TAG, "MAX30102 ready (SDA GPIO%d, SCL GPIO%d)", I2C_SDA_GPIO, I2C_SCL_GPIO);
    return true;
}

static void ow_write_bit(bool value)
{
    gpio_set_level(DS18B20_GPIO, 0);
    if (value)
    {
        esp_rom_delay_us(6);
        gpio_set_level(DS18B20_GPIO, 1);
        esp_rom_delay_us(64);
    }
    else
    {
        esp_rom_delay_us(60);
        gpio_set_level(DS18B20_GPIO, 1);
        esp_rom_delay_us(10);
    }
}

static bool ow_read_bit(void)
{
    gpio_set_level(DS18B20_GPIO, 0);
    esp_rom_delay_us(6);
    gpio_set_level(DS18B20_GPIO, 1);
    esp_rom_delay_us(9);
    bool value = gpio_get_level(DS18B20_GPIO);
    esp_rom_delay_us(55);
    return value;
}

static void ow_write_byte(uint8_t value)
{
    for (int bit = 0; bit < 8; ++bit)
        ow_write_bit((value >> bit) & 1U);
}

static uint8_t ow_read_byte(void)
{
    uint8_t value = 0;
    for (int bit = 0; bit < 8; ++bit)
        if (ow_read_bit())
            value |= 1U << bit;
    return value;
}

static bool ow_reset(void)
{
    gpio_set_level(DS18B20_GPIO, 0);
    esp_rom_delay_us(480);
    gpio_set_level(DS18B20_GPIO, 1);
    esp_rom_delay_us(70);
    bool present = !gpio_get_level(DS18B20_GPIO);
    esp_rom_delay_us(410);
    return present;
}

static uint8_t ow_crc8(const uint8_t *data, size_t length)
{
    uint8_t crc = 0;
    for (size_t index = 0; index < length; ++index)
    {
        crc ^= data[index];
        for (int bit = 0; bit < 8; ++bit)
            crc = (crc & 1U) ? ((crc >> 1) ^ 0x8CU) : (crc >> 1);
    }
    return crc;
}

static void request_temperature(void)
{
    if (!ow_reset())
    {
        s_vitals.ds18b20_ready = false;
        s_last_temperature_ms = 0;
        return;
    }
    ow_write_byte(0xCC); /* Skip ROM: one DS18B20 on the bus. */
    ow_write_byte(0x44); /* Start temperature conversion. */
    s_vitals.ds18b20_ready = true;
    s_temperature_pending = true;
    s_temperature_requested_ms = now_ms();
}

static void read_temperature(void)
{
    uint8_t scratchpad[9];
    if (!ow_reset())
    {
        s_vitals.ds18b20_ready = false;
        s_last_temperature_ms = 0;
        return;
    }
    ow_write_byte(0xCC);
    ow_write_byte(0xBE); /* Read scratchpad. */
    for (size_t index = 0; index < sizeof(scratchpad); ++index)
        scratchpad[index] = ow_read_byte();
    if (ow_crc8(scratchpad, sizeof(scratchpad)) != 0)
    {
        ESP_LOGW(TAG, "DS18B20 CRC check failed");
        s_vitals.ds18b20_ready = false;
        s_last_temperature_ms = 0;
        return;
    }
    int16_t raw = (int16_t)(((uint16_t)scratchpad[1] << 8) | scratchpad[0]);
    float temperature = raw / 16.0f;
    if (temperature >= -55.0f && temperature <= 125.0f)
    {
        s_vitals.temperature_c = temperature;
        s_last_temperature_ms = now_ms();
        s_vitals.ds18b20_ready = true;
    }
}

static void process_sample(uint32_t red, uint32_t ir, uint32_t time_ms)
{
    if (ir < FINGER_THRESHOLD)
    {
        if (s_vitals.finger_present)
            ESP_LOGI(TAG, "No finger detected");
        s_vitals.finger_present = false;
        clear_pulse_state();
        return;
    }
    if (!s_vitals.finger_present)
    {
        ESP_LOGI(TAG, "Finger detected");
        clear_pulse_state();
    }
    s_vitals.finger_present = true;

    s_ir_filter[s_ir_filter_index] = ir;
    s_ir_filter_index = (s_ir_filter_index + 1) % HR_FILTER_SIZE;
    if (s_ir_filter_count < HR_FILTER_SIZE)
        ++s_ir_filter_count;
    uint64_t filter_sum = 0;
    for (size_t index = 0; index < s_ir_filter_count; ++index)
        filter_sum += s_ir_filter[index];
    float filtered_ir = (float)filter_sum / s_ir_filter_count;
    if (s_baseline == 0.0f)
        s_baseline = filtered_ir;
    s_baseline = s_baseline * 0.99f + filtered_ir * 0.01f;
    float pulse = filtered_ir - s_baseline;

    if (s_pulse_2 < s_pulse_1 && s_pulse_1 > pulse && s_pulse_1 > 80.0f)
    {
        uint32_t interval_ms = time_ms - s_last_peak_ms;
        if (s_last_peak_ms != 0 && interval_ms >= 400 && interval_ms <= 1500)
        {
            s_bpm_buffer[s_bpm_index] = 60000.0f / interval_ms;
            s_bpm_index = (s_bpm_index + 1) % BPM_BUFFER_SIZE;
            if (s_bpm_count < BPM_BUFFER_SIZE)
                ++s_bpm_count;
            s_last_heart_ms = now_ms();
        }
        s_last_peak_ms = time_ms;
    }
    s_pulse_2 = s_pulse_1;
    s_pulse_1 = pulse;
    if (s_bpm_count)
    {
        float bpm_sum = 0.0f;
        for (size_t index = 0; index < s_bpm_count; ++index)
            bpm_sum += s_bpm_buffer[index];
        s_vitals.heart_rate_bpm = bpm_sum / s_bpm_count;
    }

    s_red_samples[s_spo2_index] = red;
    s_ir_samples[s_spo2_index] = ir;
    s_spo2_index = (s_spo2_index + 1) % SPO2_WINDOW_SIZE;
    if (s_spo2_count < SPO2_WINDOW_SIZE)
        ++s_spo2_count;
    if (s_spo2_count == SPO2_WINDOW_SIZE)
    {
        uint32_t red_min = UINT32_MAX, red_max = 0, ir_min = UINT32_MAX, ir_max = 0;
        uint64_t red_sum = 0, ir_sum = 0;
        for (size_t index = 0; index < SPO2_WINDOW_SIZE; ++index)
        {
            uint32_t r = s_red_samples[index], i = s_ir_samples[index];
            red_sum += r;
            ir_sum += i;
            if (r < red_min)
                red_min = r;
            if (r > red_max)
                red_max = r;
            if (i < ir_min)
                ir_min = i;
            if (i > ir_max)
                ir_max = i;
        }
        float red_mean = (float)red_sum / SPO2_WINDOW_SIZE;
        float ir_mean = (float)ir_sum / SPO2_WINDOW_SIZE;
        if (red_mean > 0.0f && ir_mean > 0.0f && red_max > red_min && ir_max > ir_min)
        {
            /* Demonstration estimate carried over from the working monitor; it is not clinical-grade. */
            float ratio = ((float)(red_max - red_min) / red_mean) / ((float)(ir_max - ir_min) / ir_mean);
            float estimate = 110.0f - 25.0f * ratio;
            if (estimate < 0.0f)
                estimate = 0.0f;
            if (estimate > 100.0f)
                estimate = 100.0f;
            s_vitals.spo2_percent = s_vitals.spo2_percent == 0.0f ? estimate : s_vitals.spo2_percent * 0.7f + estimate * 0.3f;
            s_last_spo2_ms = now_ms();
        }
    }
}

static void update_max30102(void)
{
    uint8_t pointers[3];
    if (max_read(REG_FIFO_WR_PTR, pointers, sizeof(pointers)) != ESP_OK)
    {
        s_vitals.max30102_ready = false;
        s_vitals.finger_present = false;
        clear_pulse_state();
        return;
    }
    uint8_t available = (pointers[0] - pointers[2]) & 0x1F;
    if (available > 8)
        available = 8; /* Keep this loop responsive even after a delayed iteration. */
    while (available--)
    {
        uint8_t data[6];
        if (max_read(REG_FIFO_DATA, data, sizeof(data)) != ESP_OK)
        {
            s_vitals.max30102_ready = false;
            s_vitals.finger_present = false;
            clear_pulse_state();
            return;
        }
        uint32_t red = ((uint32_t)(data[0] & 0x03) << 16) | ((uint32_t)data[1] << 8) | data[2];
        uint32_t ir = ((uint32_t)(data[3] & 0x03) << 16) | ((uint32_t)data[4] << 8) | data[5];
        /* FIFO averaging is 4 at 100 Hz, so samples are 40 ms apart. */
        process_sample(red, ir, (uint32_t)(now_ms() - (int64_t)available * 40));
    }
}

bool health_monitor_init(void)
{
    gpio_config_t config = {
        .pin_bit_mask = 1ULL << DS18B20_GPIO,
        .mode = GPIO_MODE_INPUT_OUTPUT_OD,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&config));
    gpio_set_level(DS18B20_GPIO, 1);
    bool max_ready = init_max30102();
    request_temperature();
    return max_ready;
}

void health_monitor_update(void)
{
    int64_t current_ms = now_ms();
    if (!s_vitals.max30102_ready && current_ms - s_last_retry_ms >= SENSOR_RETRY_INTERVAL_MS)
    {
        s_last_retry_ms = current_ms;
        init_max30102();
    }
    if (s_vitals.max30102_ready)
        update_max30102();


    if (!s_temperature_pending && current_ms - s_last_temperature_request_ms >= TEMP_REQUEST_INTERVAL_MS)
    {
        s_last_temperature_request_ms = current_ms;
        request_temperature();
    }
    if (s_temperature_pending && current_ms - s_temperature_requested_ms >= TEMP_CONVERSION_MS)
    {
        s_temperature_pending = false;
        read_temperature();
    }
    if (current_ms - s_last_report_ms >= REPORT_INTERVAL_MS)
    {
        s_last_report_ms = current_ms;
        const health_vitals_t current = health_monitor_get_vitals();
        if (current.heart_rate_valid) ESP_LOGI(TAG, "Heart rate estimate: %.1f bpm", current.heart_rate_bpm);
        if (current.spo2_valid) ESP_LOGI(TAG, "SpO2 estimate: %.1f %%", current.spo2_percent);
        if (current.temperature_valid) ESP_LOGI(TAG, "DS18B20 temperature: %.2f C", current.temperature_c);
        if (!current.heart_rate_valid && !current.spo2_valid && !current.temperature_valid)
            ESP_LOGI(TAG, "No valid sensor observations available");
    }
}

health_vitals_t health_monitor_get_vitals(void)
{
    health_vitals_t result = s_vitals;
    const int64_t now = now_ms();
    result.heart_rate_valid = result.max30102_ready && result.finger_present && s_last_heart_ms > 0 && now - s_last_heart_ms <= 3000;
    result.spo2_valid = result.max30102_ready && result.finger_present && s_last_spo2_ms > 0 && now - s_last_spo2_ms <= 3000;
    result.temperature_valid = result.ds18b20_ready && s_last_temperature_ms > 0 && now - s_last_temperature_ms <= 5000;
    return result;
}

i2c_master_bus_handle_t health_monitor_i2c_bus(void)
{
    return s_i2c_initialized ? s_i2c_bus : NULL;
}
