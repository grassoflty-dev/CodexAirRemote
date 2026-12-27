#include "thread_link.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include <string.h>

#define APP_ID 0x4180

_Static_assert(APP_ID <= ESP_APP_ID_MAX, "GATT app id");

enum
{
    SERVICE,
    DECLARATION,
    VALUE,
    CCC,
    ATTR_COUNT
};

static const uint16_t primary = ESP_GATT_UUID_PRI_SERVICE;
static const uint16_t declaration = ESP_GATT_UUID_CHAR_DECLARE;
static const uint16_t ccc = ESP_GATT_UUID_CHAR_CLIENT_CONFIG;
static const uint8_t properties = ESP_GATT_CHAR_PROP_BIT_READ | ESP_GATT_CHAR_PROP_BIT_WRITE |
                                  ESP_GATT_CHAR_PROP_BIT_NOTIFY | ESP_GATT_CHAR_PROP_BIT_WRITE_NR;
static const uint8_t service_uuid[] = {0x02, 0x00, 0x00, 0x00, 0xd0, 0x7c, 0x24, 0x96,
                                       0xb8, 0x41, 0x33, 0x48, 0xf4, 0x9b, 0x8c, 0x86};
static const uint8_t value_uuid[] = {0x02, 0x00, 0x00, 0x00, 0xd0, 0x7c, 0x24, 0x96,
                                     0xb8, 0x41, 0x33, 0x48, 0xf5, 0x9b, 0x8c, 0x86};
static const esp_gatts_attr_db_t attributes[] =
{
    {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&primary, ESP_GATT_PERM_READ,
                           16, 16, (uint8_t *)service_uuid}},
    {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration, ESP_GATT_PERM_READ,
                           1, 1, (uint8_t *)&properties}},
    {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)value_uuid,
                             ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED,
                             ESP_GATT_MAX_ATTR_LEN, 0, NULL}},
    {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_16, (uint8_t *)&ccc,
                             ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED,
                             2, 0, NULL}}
};

static esp_gatt_if_t profile = ESP_GATT_IF_NONE;
static uint16_t handles[4];
static uint16_t connection;
static bool subscribed;
static uint16_t mtu = 23;
static bool congested;
static StaticSemaphore_t storage;
static SemaphoreHandle_t lock;
static thread_request_t request;
static thread_page_t incoming;
static uint16_t received;
static uint16_t cached_index;
static uint8_t cached_step;
static uint8_t cached_flags;
static bool complete;
static uint8_t progress;
static uint32_t audio_id;
static uint16_t confirmed;
static bool audio_active;

_Static_assert(sizeof(thread_request_t) == 8, "request layout");

uint32_t thread_link_id(void)
{
    uint32_t id;

    xSemaphoreTake(lock, portMAX_DELAY);
    id = request.id;
    xSemaphoreGive(lock);

    return id;
}

/* 录音确认独立于界面请求编号，短时断线后保留最后连续收到的帧号。 */
void thread_link_audio_begin(uint32_t id)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    audio_id = id;
    confirmed = 0;
    audio_active = true;
    xSemaphoreGive(lock);
}

uint16_t thread_link_audio_confirmed(void)
{
    uint16_t value;

    xSemaphoreTake(lock, portMAX_DELAY);
    value = confirmed;
    xSemaphoreGive(lock);

    return value;
}

void thread_link_audio_end(void)
{
    xSemaphoreTake(lock, portMAX_DELAY);
    audio_active = false;
    xSemaphoreGive(lock);
}

bool thread_link_audio_ready(void)
{
    bool ready;

    if (!lock)
    {
        return false;
    }
    xSemaphoreTake(lock, portMAX_DELAY);
#if CONFIG_AIRREMOTE_AUDIO_25MS
    ready = subscribed && mtu >= 211;
#else
    ready = subscribed && mtu >= 171;
#endif
    xSemaphoreGive(lock);

    return ready;
}

esp_err_t thread_link_audio(void *data, uint16_t length)
{
    bool ready;
    bool busy;
    uint16_t conn;

    xSemaphoreTake(lock, portMAX_DELAY);
    ready = subscribed && mtu >= length + 3;
    busy = congested;
    conn = connection;
    xSemaphoreGive(lock);
    if (!ready)
    {
        return ESP_ERR_INVALID_STATE;
    }
    if (busy)
    {
        return ESP_ERR_TIMEOUT;
    }

    return esp_ble_gatts_send_indicate(profile, conn, handles[VALUE], length, data, false);
}

void thread_link_init(void)
{
    lock = xSemaphoreCreateMutexStatic(&storage);
    if (esp_ble_gatts_app_register(APP_ID) != ESP_OK)
    {
        ESP_LOGE("threads", "GATT registration failed");
    }
}

void thread_link_request(uint8_t command, uint16_t page, uint8_t row)
{
    thread_request_t packet;
    bool notify;
    uint16_t conn;

    if (!lock)
    {
        return;
    }
    xSemaphoreTake(lock, portMAX_DELAY);
    if (command == THREAD_REFRESH || command == THREAD_STATUS)
    {
        cached_step = 0;
    }
    request.id++;
    request.command = command;
    request.page = page;
    request.row = row;
    complete = false;
    progress = 0;
    received = 0;
    packet = request;
    notify = subscribed && command != 0;
    conn = connection;
    xSemaphoreGive(lock);
    if (notify)
    {
        esp_ble_gatts_send_indicate(profile, conn, handles[VALUE], sizeof(packet), (uint8_t *)&packet, false);
    }
}

uint16_t thread_link_received(void)
{
    uint16_t bytes;

    xSemaphoreTake(lock, portMAX_DELAY);
    bytes = received;
    xSemaphoreGive(lock);

    return bytes;
}

uint8_t thread_link_take_progress(void)
{
    uint8_t stage;

    xSemaphoreTake(lock, portMAX_DELAY);
    stage = progress;
    progress = 0;
    xSemaphoreGive(lock);

    return stage;
}

/* 单行回传只占接收区第一行。第二行用于移动时的临时交换，第三行保留刚滑出的标题。 */
bool thread_link_shift(thread_page_t *page, uint16_t index, uint8_t step)
{
    size_t size = 2 * THREAD_HALF_BYTES;
    bool previous = step == THREAD_STEP_PREV;
    bool hit;
    uint8_t *bitmap = page->bitmap;
    uint8_t *cached = incoming.bitmap + 2 * size;
    uint8_t *swap = incoming.bitmap + size;
    uint8_t flags = page->flags;

    xSemaphoreTake(lock, portMAX_DELAY);
    hit = cached_step == step && cached_index == index && !request.command;
    request.command = 0;
    complete = false;
    if (hit)
    {
        memcpy(swap, cached, size);
    }
    memcpy(cached, bitmap + (previous ? 2 * size : 0), size);
    memmove(bitmap + (previous ? size : 0), bitmap + (previous ? 0 : size), 2 * size);
    if (hit)
    {
        memcpy(bitmap + (previous ? 0 : 2 * size), swap, size);
    }
    page->flags = hit ? cached_flags : (previous ? THREAD_NEXT : THREAD_PREV);
    cached_flags = flags;
    cached_index = previous ? index + 1 : index - 1;
    cached_step = previous ? THREAD_STEP_NEXT : THREAD_STEP_PREV;
    xSemaphoreGive(lock);

    return hit;
}

bool thread_link_take(thread_page_t *page)
{
    bool ready;

    if (!lock)
    {
        return false;
    }
    xSemaphoreTake(lock, portMAX_DELAY);
    ready = complete;
    if (ready)
    {
        if (incoming.flags == THREAD_UNCHANGED)
        {
            page->flags &= THREAD_PREV | THREAD_NEXT;
        }
        else if ((!incoming.count && (incoming.flags & (THREAD_ERROR | THREAD_STALE))) ||
                 (request.command >= THREAD_OPEN && request.command != THREAD_STATUS))
        {
            page->flags = (page->flags & (THREAD_PREV | THREAD_NEXT)) | incoming.flags;
        }
        else if (request.command == THREAD_PAGE && !incoming.count && (request.row & THREAD_EXTENDED))
        {
            page->flags = incoming.flags & (THREAD_PREV | THREAD_NEXT);
        }
        else if (incoming.count == 1)
        {
            uint16_t offset = (request.row & ~THREAD_PAGE_COMPRESSION) == THREAD_STEP_PREV ? 0 : 4 * THREAD_HALF_BYTES;

            if (request.command == THREAD_STATUS)
            {
                offset = ((incoming.flags >> 2) & 3) * 2 * THREAD_HALF_BYTES;
            }
            memcpy(page->bitmap + offset, incoming.bitmap, 2 * THREAD_HALF_BYTES);
            page->flags = incoming.flags & (THREAD_PREV | THREAD_NEXT);
        }
        else
        {
            cached_step = 0;
            memcpy(page, &incoming, sizeof(*page));
        }
        complete = false;
        request.command = 0;
    }
    xSemaphoreGive(lock);

    return ready;
}

/* 压缩分片中的非零字节原样传送，零字节后跟连续零的数量。偏移按解码后长度计。 */
static bool unpack_chunk(const uint8_t *data, uint16_t size, uint16_t capacity, uint16_t *written)
{
    uint16_t used = 0;
    uint16_t run;
    uint8_t value;

    for (uint16_t i = 0; i < size; i++)
    {
        value = data[i];
        run = 1;
        if (!value)
        {
            if (++i >= size || !data[i])
            {
                return false;
            }
            run = data[i];
        }
        if (run > capacity - used)
        {
            return false;
        }
        memset(incoming.bitmap + received + used, value, run);
        used += run;
    }
    *written = used;

    return true;
}

/* 每个分片带请求号和偏移，过期响应、错序分片及超长标题都不能覆盖当前页面。 */
static esp_gatt_status_t receive_chunk(const uint8_t *data, uint16_t length)
{
    uint32_t id;
    uint16_t offset;
    uint16_t size;
    uint8_t count;
    uint8_t flags;
    bool single_row;
    bool status_row;
    bool packed;
    uint8_t direction;
    uint16_t expected;

    if (length == 6)
    {
        memcpy(&id, data, 4);
        memcpy(&offset, data + 4, 2);
        if (audio_active && id == audio_id && offset > confirmed && offset <= 3001)
        {
            confirmed = offset;
        }

        return ESP_GATT_OK;
    }
    if (length < 8)
    {
        return ESP_GATT_INVALID_ATTR_LEN;
    }
    memcpy(&id, data, 4);
    memcpy(&offset, data + 4, 2);
    packed = (data[6] & THREAD_PACKED_COUNT) != 0;
    count = data[6] & ~THREAD_PACKED_COUNT;
    direction = request.row & ~THREAD_PAGE_COMPRESSION;
    if (request.command == THREAD_PAGE)
    {
        direction &= ~THREAD_EXTENDED;
    }
    expected = count * 2 * THREAD_HALF_BYTES;
    flags = data[7];
    size = length - 8;
    if (id != request.id || !request.command || complete)
    {
        return ESP_GATT_OK;
    }
    if (packed && (!(request.row & THREAD_PAGE_COMPRESSION) || !count))
    {
        return ESP_GATT_INVALID_ATTR_LEN;
    }
    if (request.command == THREAD_SEND && request.row == THREAD_EXTENDED && !offset && !count && !size &&
        (flags == THREAD_PROGRESS_DICTATION || flags == THREAD_PROGRESS_CONFIRM))
    {
        progress = flags;

        return ESP_GATT_OK;
    }
    status_row = request.command == THREAD_STATUS && direction == THREAD_EXTENDED &&
                 count == 1 && flags >= THREAD_EXTENDED && flags < THREAD_EXTENDED + 12;
    single_row = status_row || (request.command == THREAD_PAGE &&
                 (direction == THREAD_STEP_PREV || direction == THREAD_STEP_NEXT));
    if (offset != received || count > THREAD_ROWS || (!status_row && (flags & ~127)) ||
        (flags == THREAD_UNCONFIRMED && request.command != THREAD_SEND) ||
        (flags == THREAD_UNCHANGED && request.command != THREAD_STATUS) ||
        (flags == (THREAD_RECORDING | THREAD_RESUME) && request.command != THREAD_START) ||
        (count && (count != THREAD_ROWS && !(count == 1 && single_row))) ||
        (count && !status_row && (flags & ~(THREAD_PREV | THREAD_NEXT))) ||
        (request.command >= THREAD_OPEN && request.command != THREAD_STATUS && count) ||
        offset > expected || (!packed && size > expected - offset) || (!size && count))
    {
        return ESP_GATT_INVALID_ATTR_LEN;
    }
    if (offset && (count != incoming.count || flags != incoming.flags))
    {
        return ESP_GATT_INVALID_PDU;
    }
    if (count == THREAD_ROWS)
    {
        cached_step = 0;
    }
    incoming.count = count;
    incoming.flags = flags;
    if (packed)
    {
        if (!unpack_chunk(data + 8, size, expected - offset, &size))
        {
            return ESP_GATT_INVALID_ATTR_LEN;
        }
    }
    else
    {
        memcpy(incoming.bitmap + offset, data + 8, size);
    }
    received += size;
    complete = received == expected;

    return ESP_GATT_OK;
}

static void read_value(esp_gatt_if_t interface, esp_ble_gatts_cb_param_t *param)
{
    esp_gatt_rsp_t response = {0};
    uint16_t enabled;

    response.attr_value.handle = param->read.handle;
    xSemaphoreTake(lock, portMAX_DELAY);
    if (param->read.handle == handles[CCC])
    {
        enabled = subscribed;
        response.attr_value.len = sizeof(enabled);
        memcpy(response.attr_value.value, &enabled, sizeof(enabled));
    }
    else
    {
        response.attr_value.len = sizeof(request);
        memcpy(response.attr_value.value, &request, sizeof(request));
    }
    xSemaphoreGive(lock);
    esp_ble_gatts_send_response(interface, param->read.conn_id, param->read.trans_id, ESP_GATT_OK, &response);
}

static void write_value(esp_gatt_if_t interface, esp_ble_gatts_cb_param_t *param)
{
    esp_gatt_status_t status = ESP_GATT_INVALID_PDU;

    xSemaphoreTake(lock, portMAX_DELAY);
    if (!param->write.is_prep && param->write.handle == handles[CCC] && param->write.len == 2 &&
        param->write.value[1] == 0 && param->write.value[0] <= 1)
    {
        subscribed = param->write.value[0] == 1;
        connection = param->write.conn_id;
        status = ESP_GATT_OK;
    }
    else if (!param->write.is_prep && param->write.handle == handles[VALUE])
    {
        status = receive_chunk(param->write.value, param->write.len);
    }
    xSemaphoreGive(lock);
    if (param->write.need_rsp)
    {
        esp_ble_gatts_send_response(interface, param->write.conn_id, param->write.trans_id, status, NULL);
    }
}

/* 独立 GATT profile 的订阅写入不能进入鼠标 CCCD 持久化路径。 */
bool thread_link_event(esp_gatts_cb_event_t event, esp_gatt_if_t interface, esp_ble_gatts_cb_param_t *param)
{
    if (event == ESP_GATTS_REG_EVT && param->reg.app_id == APP_ID)
    {
        if (param->reg.status == ESP_GATT_OK)
        {
            profile = interface;
            esp_ble_gatts_create_attr_tab(attributes, interface, ATTR_COUNT, 0);
        }

        return true;
    }
    if (interface == ESP_GATT_IF_NONE || interface != profile)
    {
        return false;
    }
    if (event == ESP_GATTS_CREAT_ATTR_TAB_EVT && param->add_attr_tab.status == ESP_GATT_OK &&
        param->add_attr_tab.num_handle == ATTR_COUNT)
    {
        memcpy(handles, param->add_attr_tab.handles, sizeof(handles));
        esp_ble_gatts_start_service(handles[SERVICE]);
    }
    else if (event == ESP_GATTS_START_EVT)
    {
        ESP_LOGI("threads", "Codex GATT service status=%d", param->start.status);
    }
    else if (event == ESP_GATTS_READ_EVT)
    {
        read_value(interface, param);
    }
    else if (event == ESP_GATTS_WRITE_EVT)
    {
        write_value(interface, param);
    }
    else if (event == ESP_GATTS_MTU_EVT || event == ESP_GATTS_CONGEST_EVT)
    {
        xSemaphoreTake(lock, portMAX_DELAY);
        if (event == ESP_GATTS_MTU_EVT)
        {
            mtu = param->mtu.mtu;
        }
        else
        {
            congested = param->congest.congested;
        }
        xSemaphoreGive(lock);
    }
    else if (event == ESP_GATTS_DISCONNECT_EVT)
    {
        xSemaphoreTake(lock, portMAX_DELAY);
        subscribed = false;
        cached_step = 0;
        mtu = 23;
        congested = false;
        if (request.command != THREAD_SEND && request.command != THREAD_CANCEL)
        {
            request.command = 0;
            progress = 0;
            complete = false;
        }
        xSemaphoreGive(lock);
    }

    return true;
}
