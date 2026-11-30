/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "virtio_gpu.h"

#include <stdlib.h>
#include <string.h>

/* VirtIO 1.2 §5.7, split queues and little-endian 2D commands. */
enum {
    GPU_GET_DISPLAY_INFO = 0x0100,
    GPU_CREATE_2D = 0x0101,
    GPU_UNREF = 0x0102,
    GPU_SET_SCANOUT = 0x0103,
    GPU_FLUSH = 0x0104,
    GPU_TRANSFER = 0x0105,
    GPU_ATTACH_BACKING = 0x0106,
    GPU_DETACH_BACKING = 0x0107,
    GPU_GET_EDID = 0x010a,
    GPU_UPDATE_CURSOR = 0x0300,
    GPU_MOVE_CURSOR = 0x0301,
    GPU_OK = 0x1100,
    GPU_DISPLAY_INFO = 0x1101,
    GPU_EDID = 0x1104,
    GPU_ERR_UNSPEC = 0x1200,
    GPU_ERR_OUT_OF_MEMORY = 0x1201,
    GPU_ERR_SCANOUT = 0x1202,
    GPU_ERR_RESOURCE = 0x1203,
    GPU_ERR_PARAMETER = 0x1205,
    GPU_FORMAT_BGRA = 1,
    GPU_FORMAT_BGRX = 2,
    GPU_FLAG_FENCE = 1,
    GPU_FEATURE_EDID = 1 << 1,
    GPU_DEFAULT_WIDTH = 1280,
    GPU_DEFAULT_HEIGHT = 960,
    GPU_MAX_RESOURCES = 32,
    GPU_MAX_BACKING_ENTRIES = 8192,
    GPU_RESOURCE_BUDGET = 96 * 1024 * 1024,
};

typedef struct GpuHeader {
    uint32_t type, flags;
    uint64_t fence;
    uint32_t context, ring;
} GpuHeader;

typedef struct GpuRect {
    uint32_t x, y, width, height;
} GpuRect;

typedef struct GpuBacking {
    const uint8_t *bytes;
    uint32_t offset, length;
} GpuBacking;

typedef struct GpuResource {
    uint32_t id, width, height;
    uint8_t *pixels;
    GpuBacking *backing;
    uint32_t backing_count, backing_size;
} GpuResource;

typedef struct HvGpu {
    HvVirtio virtio;
    HvFbDisplay *display;
    GpuResource resources[GPU_MAX_RESOURCES];
    size_t allocated;
    uint32_t scanout_id;
    GpuRect scanout;
    uint8_t edid[128];
} HvGpu;

_Static_assert(sizeof(GpuHeader) == 24, "VirtIO GPU control header");

static void detailed_timing(uint8_t *d, uint32_t w, uint32_t h) {
    /* Synthetic 60 Hz timing with reduced blanking for the virtual connector. */
    const uint32_t hb = 160, vb = 48;
    uint32_t clock = ((w + hb) * (h + vb) * 60 + 5000) / 10000;
    d[0] = (uint8_t)clock;
    d[1] = (uint8_t)(clock >> 8);
    d[2] = (uint8_t)w;
    d[3] = (uint8_t)hb;
    d[4] = (uint8_t)(((w >> 8) << 4) | (hb >> 8));
    d[5] = (uint8_t)h;
    d[6] = (uint8_t)vb;
    d[7] = (uint8_t)(((h >> 8) << 4) | (vb >> 8));
    d[8] = 48;
    d[9] = 32;
    d[10] = 0x34;
    d[12] = 250;
    d[13] = 188;
    d[17] = 0x1a;
}

static void make_edid(uint8_t edid[128]) {
    const uint8_t magic[] = {0, 255, 255, 255, 255, 255, 255, 0};
    memcpy(edid, magic, sizeof magic);
    edid[8] = 0x5d; /* Vendor code WIN */
    edid[9] = 0x2e;
    edid[10] = 1;
    edid[16] = 1;
    edid[17] = 36; /* 2026 */
    edid[18] = 1;
    edid[19] = 4;
    edid[20] = 0x80; /* Digital input */
    edid[21] = 25;
    edid[22] = 19;
    edid[23] = 120; /* Gamma 2.2 */
    edid[24] = 0x06; /* sRGB and preferred timing */
    edid[35] = 0x01; /* 800 × 600 at 60 Hz */
    edid[36] = 0x08; /* 1024 × 768 at 60 Hz */
    memset(edid + 38, 1, 16);
    const uint16_t standard_widths[] = {1152, 1440, 1600, 1920};
    for (size_t i = 0; i < sizeof standard_widths / sizeof standard_widths[0]; i++) {
        edid[38 + i * 2] = (uint8_t)(standard_widths[i] / 8 - 31);
        edid[39 + i * 2] = 0x40; /* 4:3 at 60 Hz */
    }
    detailed_timing(edid + 54, GPU_DEFAULT_WIDTH, GPU_DEFAULT_HEIGHT);
    detailed_timing(edid + 72, 2048, 1536);
    detailed_timing(edid + 90, 2732, 2048);
    detailed_timing(edid + 108, HV_DISPLAY_MAX_WIDTH, HV_DISPLAY_MAX_HEIGHT);
    uint8_t sum = 0;
    for (size_t i = 0; i < 127; i++) sum += edid[i];
    edid[127] = (uint8_t)-sum;
}

static GpuResource *find_resource(HvGpu *gpu, uint32_t id) {
    if (id)
        for (size_t i = 0; i < GPU_MAX_RESOURCES; i++)
            if (gpu->resources[i].id == id) return &gpu->resources[i];
    return NULL;
}

static void clear_scanout(HvGpu *gpu) {
    gpu->scanout_id = 0;
    hv_fb_display_clear_scanout(gpu->display);
}

static void free_resource(HvGpu *gpu, GpuResource *res) {
    if (!res->id) return;
    if (gpu->scanout_id == res->id) clear_scanout(gpu);
    gpu->allocated -= (size_t)res->width * res->height * 4;
    free(res->backing);
    free(res->pixels);
    *res = (GpuResource){0};
}

static void gpu_reset(HvVirtio *v) {
    HvGpu *gpu = v->dev;
    for (size_t i = 0; i < GPU_MAX_RESOURCES; i++) free_resource(gpu, &gpu->resources[i]);
    hv_fb_display_set_cursor(gpu->display, 0, 0, 0, 0, NULL);
}

static uint32_t create_resource(HvGpu *gpu, uint32_t id, uint32_t format, uint32_t w, uint32_t h) {
    if (!id || find_resource(gpu, id)) return GPU_ERR_RESOURCE;
    if (!w || !h || w > HV_DISPLAY_MAX_WIDTH || h > HV_DISPLAY_MAX_HEIGHT ||
        (format != GPU_FORMAT_BGRA && format != GPU_FORMAT_BGRX)) return GPU_ERR_PARAMETER;
    size_t bytes = (size_t)w * h * 4;
    if (bytes > GPU_RESOURCE_BUDGET - gpu->allocated) return GPU_ERR_OUT_OF_MEMORY;
    for (size_t i = 0; i < GPU_MAX_RESOURCES; i++) {
        GpuResource *res = &gpu->resources[i];
        if (res->id) continue;
        uint8_t *pixels = calloc(1, bytes);
        if (!pixels) return GPU_ERR_OUT_OF_MEMORY;
        *res = (GpuResource){.id = id, .width = w, .height = h, .pixels = pixels};
        gpu->allocated += bytes;
        return GPU_OK;
    }
    return GPU_ERR_OUT_OF_MEMORY;
}

static uint32_t attach_backing(HvVirtio *v, const HvVirtqElem *elem, GpuResource *res, uint32_t count) {
    if (!count || count > GPU_MAX_BACKING_ENTRIES || res->backing) return GPU_ERR_PARAMETER;
    GpuBacking *spans = calloc(count, sizeof *spans);
    if (!spans) return GPU_ERR_OUT_OF_MEMORY;
    uint32_t total = 0;
    for (uint32_t i = 0; i < count; i++) {
        struct { uint64_t address; uint32_t length, padding; } entry;
        uint32_t offset = sizeof(GpuHeader) + 8 + i * sizeof entry;
        if (hv_virtq_read(v, elem, offset, &entry, sizeof entry) != sizeof entry ||
            !entry.length || entry.length > GPU_RESOURCE_BUDGET - total ||
            entry.address > UINT64_MAX - entry.length) {
            free(spans);
            return GPU_ERR_PARAMETER;
        }
        const uint8_t *bytes = hv_phys_ptr(v->m, entry.address, entry.length);
        if (!bytes) {
            free(spans);
            return GPU_ERR_PARAMETER;
        }
        spans[i] = (GpuBacking){bytes, total, entry.length};
        total += entry.length;
    }
    if (total < (size_t)res->width * res->height * 4) {
        free(spans);
        return GPU_ERR_PARAMETER;
    }
    res->backing = spans;
    res->backing_count = count;
    res->backing_size = total;
    return GPU_OK;
}

static int valid_rect(const GpuResource *res, GpuRect r) {
    return r.width && r.height && r.x < res->width && r.y < res->height &&
           r.width <= res->width - r.x && r.height <= res->height - r.y;
}

static const uint8_t *pixel_at(const GpuResource *res, uint32_t x, uint32_t y) {
    return res->pixels + ((size_t)y * res->width + x) * 4;
}

static uint32_t transfer(const GpuResource *res, GpuRect r, uint64_t offset) {
    if (!valid_rect(res, r) || !res->backing || offset >= res->backing_size) return GPU_ERR_PARAMETER;
    uint32_t stride = res->width * 4, row_bytes = r.width * 4;
    if (offset + (uint64_t)(r.height - 1) * stride + row_bytes > res->backing_size)
        return GPU_ERR_PARAMETER;
    uint32_t index = 0;
    for (uint32_t row = 0; row < r.height; row++) {
        uint32_t pos = (uint32_t)offset + row * stride;
        uint8_t *target = res->pixels + (size_t)(r.y + row) * stride + r.x * 4;
        uint32_t left = row_bytes;
        while (left) {
            while (index < res->backing_count &&
                   pos >= res->backing[index].offset + res->backing[index].length) index++;
            if (index == res->backing_count) return GPU_ERR_PARAMETER;
            const GpuBacking *span = &res->backing[index];
            uint32_t start = pos - span->offset;
            uint32_t bytes = span->length - start;
            if (bytes > left) bytes = left;
            memcpy(target, span->bytes + start, bytes);
            pos += bytes;
            target += bytes;
            left -= bytes;
        }
    }
    return GPU_OK;
}

static uint32_t flush(HvGpu *gpu, const GpuResource *res, GpuRect r) {
    if (!valid_rect(res, r)) return GPU_ERR_PARAMETER;
    if (res->id != gpu->scanout_id) return GPU_OK;
    GpuRect s = gpu->scanout;
    uint32_t x0 = r.x > s.x ? r.x : s.x;
    uint32_t y0 = r.y > s.y ? r.y : s.y;
    uint32_t x1 = r.x + r.width < s.x + s.width ? r.x + r.width : s.x + s.width;
    uint32_t y1 = r.y + r.height < s.y + s.height ? r.y + r.height : s.y + s.height;
    if (x0 < x1 && y0 < y1) {
        hv_fb_display_update_scanout(gpu->display, x0 - s.x, y0 - s.y, x1 - x0, y1 - y0,
                                     pixel_at(res, x0, y0), res->width * 4);
    }
    return GPU_OK;
}

static uint32_t set_scanout(HvGpu *gpu, uint32_t head, uint32_t id, GpuRect rect) {
    if (head != 0) return GPU_ERR_SCANOUT;
    if (!id) {
        clear_scanout(gpu);
        return GPU_OK;
    }
    GpuResource *res = find_resource(gpu, id);
    if (!res) return GPU_ERR_RESOURCE;
    if (!valid_rect(res, rect)) return GPU_ERR_PARAMETER;
    if (hv_fb_display_set_scanout(gpu->display, rect.width, rect.height,
                                  pixel_at(res, rect.x, rect.y), res->width * 4) != 0)
        return GPU_ERR_OUT_OF_MEMORY;
    gpu->scanout = rect;
    gpu->scanout_id = id;
    return GPU_OK;
}

static uint32_t gpu_control(HvVirtio *v, const HvVirtqElem *elem) {
    HvGpu *gpu = v->dev;
    GpuHeader request;
    if (hv_virtq_read(v, elem, 0, &request, sizeof request) != sizeof request) return 0;
    union {
        GpuHeader header;
        struct {
            GpuHeader header;
            struct { GpuRect rect; uint32_t enabled, flags; } heads[16];
        } display;
        struct { GpuHeader header; uint32_t size, padding; uint8_t bytes[1024]; } edid;
    } response = {0};
    response.header.type = GPU_ERR_PARAMETER;
    response.header.flags = request.flags & GPU_FLAG_FENCE;
    response.header.fence = request.fence;
    response.header.context = request.context;
    uint32_t response_size = sizeof(GpuHeader);
    const uint32_t off = sizeof request;

    switch (request.type) {
    case GPU_GET_DISPLAY_INFO:
        response.header.type = GPU_DISPLAY_INFO;
        response.display.heads[0].enabled = 1;
        response.display.heads[0].rect.width = GPU_DEFAULT_WIDTH;
        response.display.heads[0].rect.height = GPU_DEFAULT_HEIGHT;
        response_size = sizeof response.display;
        break;
    case GPU_GET_EDID: {
        uint32_t head[2];
        if (hv_virtq_read(v, elem, off, head, sizeof head) != sizeof head) break;
        if (head[0] != 0) {
            response.header.type = GPU_ERR_SCANOUT;
            break;
        }
        response.header.type = GPU_EDID;
        response.edid.size = sizeof gpu->edid;
        memcpy(response.edid.bytes, gpu->edid, sizeof gpu->edid);
        response_size = sizeof response.edid;
        break;
    }
    case GPU_CREATE_2D: {
        uint32_t args[4];
        if (hv_virtq_read(v, elem, off, args, sizeof args) == sizeof args)
            response.header.type = create_resource(gpu, args[0], args[1], args[2], args[3]);
        break;
    }
    case GPU_SET_SCANOUT: case GPU_FLUSH: {
        struct { GpuRect rect; uint32_t first, second; } args;
        if (hv_virtq_read(v, elem, off, &args, sizeof args) != sizeof args) break;
        if (request.type == GPU_SET_SCANOUT) {
            response.header.type = set_scanout(gpu, args.first, args.second, args.rect);
        } else {
            GpuResource *res = find_resource(gpu, args.first);
            response.header.type = res ? flush(gpu, res, args.rect) : GPU_ERR_RESOURCE;
        }
        break;
    }
    case GPU_TRANSFER: {
        struct { GpuRect rect; uint64_t offset; uint32_t id, padding; } args;
        if (hv_virtq_read(v, elem, off, &args, sizeof args) != sizeof args) break;
        GpuResource *res = find_resource(gpu, args.id);
        response.header.type = res ? transfer(res, args.rect, args.offset) : GPU_ERR_RESOURCE;
        break;
    }
    case GPU_UNREF: case GPU_ATTACH_BACKING: case GPU_DETACH_BACKING: {
        uint32_t args[2];
        if (hv_virtq_read(v, elem, off, args, sizeof args) != sizeof args) break;
        GpuResource *res = find_resource(gpu, args[0]);
        if (!res) {
            response.header.type = GPU_ERR_RESOURCE;
        } else if (request.type == GPU_ATTACH_BACKING) {
            response.header.type = attach_backing(v, elem, res, args[1]);
        } else {
            if (request.type == GPU_UNREF) {
                free_resource(gpu, res);
            } else {
                free(res->backing);
                res->backing = NULL;
                res->backing_count = res->backing_size = 0;
            }
            response.header.type = GPU_OK;
        }
        break;
    }
    default:
        response.header.type = GPU_ERR_UNSPEC;
        break;
    }
    return hv_virtq_write(v, elem, 0, &response, response_size);
}

static void gpu_cursor(HvVirtio *v, const HvVirtqElem *elem) {
    HvGpu *gpu = v->dev;
    struct {
        GpuHeader header;
        uint32_t scanout, x, y, padding;
        uint32_t resource, hot_x, hot_y, padding2;
    } cursor;
    if (hv_virtq_read(v, elem, 0, &cursor, sizeof cursor) != sizeof cursor || cursor.scanout != 0) return;
    if (cursor.header.type == GPU_MOVE_CURSOR) {
        hv_fb_display_move_cursor(gpu->display, cursor.x, cursor.y);
    } else if (cursor.header.type == GPU_UPDATE_CURSOR) {
        GpuResource *res = find_resource(gpu, cursor.resource);
        if (cursor.resource && (!res || res->width != HV_DISPLAY_CURSOR_SIZE ||
                                 res->height != HV_DISPLAY_CURSOR_SIZE ||
                                 cursor.hot_x >= res->width || cursor.hot_y >= res->height)) return;
        hv_fb_display_set_cursor(gpu->display, cursor.x, cursor.y, cursor.hot_x, cursor.hot_y,
                                 res ? res->pixels : NULL);
    }
}

static void gpu_notify(HvVirtio *v, int queue) {
    HvVirtqElem elem;
    unsigned completed = 0;
    while (completed < v->q[queue].size) {
        int result = hv_virtq_pop(v, queue, &elem);
        if (!result) break;
        uint32_t written = result > 0 && queue == 0 ? gpu_control(v, &elem) : 0;
        if (result > 0 && queue == 1) gpu_cursor(v, &elem);
        hv_virtq_push(v, queue, &elem, written);
        completed++;
    }
    if (completed) hv_virtio_queue_interrupt(v, queue);
}

HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display) {
    HvGpu *gpu = calloc(1, sizeof *gpu);
    if (!gpu) return NULL;
    HvVirtio *virtio = &gpu->virtio;
    hv_virtio_init(virtio, m, 16, 0x038000, 2, GPU_FEATURE_EDID);
    hv_virtio_enable_msix(virtio);
    virtio->dev = gpu;
    virtio->notify = gpu_notify;
    virtio->on_reset = gpu_reset;
    virtio->config_len = 16;
    virtio->config[8] = 1; /* num_scanouts */
    gpu->display = display;
    make_edid(gpu->edid);
    if (hv_pcie_attach(bus, &virtio->pci) < 0) {
        free(gpu);
        return NULL;
    }
    return virtio;
}
