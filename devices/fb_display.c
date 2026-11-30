#include "fb_display.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* RAMFBCfg written by EDK2 QemuRamFbDxe via fw_cfg DMA to "etc/ramfb" (28 bytes, big-endian):
   struct RAMFBCfg {
       uint64_t addr;
       uint32_t fourcc;
       uint32_t flags;
       uint32_t width;
       uint32_t height;
       uint32_t stride;
   } __attribute__((packed));
*/

static uint32_t be32(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return __builtin_bswap32(v);
}

static uint64_t be64(const uint8_t *p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return __builtin_bswap64(v);
}

static void on_ramfb_write(void *opaque, const uint8_t *data, uint32_t len) {
    HvFbDisplay *fb = opaque;
    if (len < 28) return;

    uint64_t addr = be64(data + 0);
    uint32_t fourcc = be32(data + 8);
    uint32_t width = be32(data + 16);
    uint32_t height = be32(data + 20);
    uint32_t stride = be32(data + 24);

    if (width < 64 || width > 8192 || height < 64 || height > 8192) return;
    if (stride == 0) stride = width * 4;
    if (stride < width * 2 || stride > 65536) return;

    uint64_t total_bytes = (uint64_t)stride * (height - 1) + (uint64_t)width * 4;
    void *host_ptr = hv_phys_ptr(fb->m, addr, total_bytes);
    if (!host_ptr) {
        fprintf(stderr, "winvm: ramfb ignored invalid PA 0x%llx (%ux%u stride %u)\n",
                (unsigned long long)addr, width, height, stride);
        return;
    }

    pthread_mutex_lock(&fb->mu);
    fb->fb_pa = addr;
    fb->fb_host = (const uint8_t *)host_ptr;
    fb->width = width;
    fb->height = height;
    fb->stride = stride;
    fb->fourcc = fourcc;
    fb->active = 1;
    pthread_mutex_unlock(&fb->mu);

    fprintf(stderr, "winvm: ramfb configured %ux%u stride=%u fourcc=0x%08x at PA 0x%llx\n",
            width, height, stride, fourcc, (unsigned long long)addr);
}

HvFbDisplay *hv_fb_display_create(HvMachine *m, HvFwCfg *fw_cfg) {
    HvFbDisplay *fb = calloc(1, sizeof *fb);
    fb->m = m;
    pthread_mutex_init(&fb->mu, NULL);
    if (fw_cfg) {
        hv_fw_cfg_add_writable_file(fw_cfg, "etc/ramfb", 28, on_ramfb_write, fb);
    }
    return fb;
}

int hv_fb_display_lock_frame(HvFbDisplay *fb, const uint8_t **pixels, uint32_t *w, uint32_t *h,
                            uint32_t *stride, uint64_t *generation) {
    if (!fb) return -1;
    pthread_mutex_lock(&fb->mu);
    if (fb->scanout_width) {
        *pixels = fb->scanout;
        *w = fb->scanout_width;
        *h = fb->scanout_height;
        *stride = fb->scanout_width * 4;
        if (generation) *generation = fb->scanout_generation;
    } else if (fb->active && fb->fb_host && fb->width && fb->height) {
        *pixels = fb->fb_host;
        *w = fb->width;
        *h = fb->height;
        *stride = fb->stride;
        if (generation) *generation = 0;
    } else {
        pthread_mutex_unlock(&fb->mu);
        return -1;
    }
    return 0;
}

void hv_fb_display_unlock_frame(HvFbDisplay *fb) {
    pthread_mutex_unlock(&fb->mu);
}

/* Keep a copy of pixels beneath the cursor so guest updates and cursor moves
   use one composed image for both the Metal presenter and screenshots. */
static void composite_cursor(HvFbDisplay *fb, int draw) {
    if (!fb->scanout || !fb->cursor_visible) return;
    int64_t left = (int64_t)fb->cursor_x - fb->cursor_hot_x;
    int64_t top = (int64_t)fb->cursor_y - fb->cursor_hot_y;
    for (uint32_t y = 0; y < HV_DISPLAY_CURSOR_SIZE; y++) {
        int64_t dy = top + y;
        if (dy < 0 || dy >= fb->scanout_height) continue;
        for (uint32_t x = 0; x < HV_DISPLAY_CURSOR_SIZE; x++) {
            int64_t dx = left + x;
            if (dx < 0 || dx >= fb->scanout_width) continue;
            size_t offset = (y * HV_DISPLAY_CURSOR_SIZE + x) * 4;
            uint8_t *pixel = fb->scanout + ((size_t)dy * fb->scanout_width + (size_t)dx) * 4;
            if (draw) {
                const uint8_t *cursor = fb->cursor + offset;
                memcpy(fb->cursor_background + offset, pixel, 4);
                for (unsigned c = 0; c < 3; c++)
                    pixel[c] = (uint8_t)((cursor[c] * cursor[3] + pixel[c] * (255 - cursor[3]) + 127) / 255);
            } else {
                memcpy(pixel, fb->cursor_background + offset, 4);
            }
        }
    }
}

static void copy_scanout(HvFbDisplay *fb, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                         const uint8_t *pixels, uint32_t stride) {
    size_t pitch = (size_t)fb->scanout_width * 4;
    uint8_t *target = fb->scanout + (size_t)y * pitch + (size_t)x * 4;
    for (uint32_t row = 0; row < h; row++)
        memcpy(target + row * pitch, pixels + (size_t)row * stride, (size_t)w * 4);
    ++fb->scanout_generation;
}

int hv_fb_display_set_scanout(HvFbDisplay *fb, uint32_t w, uint32_t h, const uint8_t *pixels, uint32_t stride) {
    if (!w || !h || w > HV_DISPLAY_MAX_WIDTH || h > HV_DISPLAY_MAX_HEIGHT || stride < w * 4) return -1;
    pthread_mutex_lock(&fb->mu);
    uint8_t *scanout = realloc(fb->scanout, (size_t)w * h * 4);
    if (!scanout) {
        pthread_mutex_unlock(&fb->mu);
        return -1;
    }
    fb->scanout = scanout;
    fb->scanout_width = w;
    fb->scanout_height = h;
    copy_scanout(fb, 0, 0, w, h, pixels, stride);
    composite_cursor(fb, 1);
    pthread_mutex_unlock(&fb->mu);
    return 0;
}

void hv_fb_display_update_scanout(HvFbDisplay *fb, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                  const uint8_t *pixels, uint32_t stride) {
    pthread_mutex_lock(&fb->mu);
    if (x < fb->scanout_width && y < fb->scanout_height &&
        w && h && w <= fb->scanout_width - x && h <= fb->scanout_height - y && stride >= w * 4) {
        composite_cursor(fb, 0);
        copy_scanout(fb, x, y, w, h, pixels, stride);
        composite_cursor(fb, 1);
    }
    pthread_mutex_unlock(&fb->mu);
}

void hv_fb_display_clear_scanout(HvFbDisplay *fb) {
    pthread_mutex_lock(&fb->mu);
    fb->scanout_width = fb->scanout_height = 0;
    free(fb->scanout);
    fb->scanout = NULL;
    pthread_mutex_unlock(&fb->mu);
}

void hv_fb_display_set_cursor(HvFbDisplay *fb, uint32_t x, uint32_t y,
                               uint32_t hot_x, uint32_t hot_y, const uint8_t *pixels) {
    pthread_mutex_lock(&fb->mu);
    composite_cursor(fb, 0);
    fb->cursor_visible = pixels != NULL;
    if (pixels) memcpy(fb->cursor, pixels, sizeof fb->cursor);
    fb->cursor_x = x;
    fb->cursor_y = y;
    fb->cursor_hot_x = hot_x;
    fb->cursor_hot_y = hot_y;
    composite_cursor(fb, 1);
    ++fb->scanout_generation;
    pthread_mutex_unlock(&fb->mu);
}

void hv_fb_display_move_cursor(HvFbDisplay *fb, uint32_t x, uint32_t y) {
    pthread_mutex_lock(&fb->mu);
    if (fb->cursor_visible && (x != fb->cursor_x || y != fb->cursor_y)) {
        composite_cursor(fb, 0);
        fb->cursor_x = x;
        fb->cursor_y = y;
        composite_cursor(fb, 1);
        ++fb->scanout_generation;
    }
    pthread_mutex_unlock(&fb->mu);
}
