/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef WINDOWSIOS_VIRTIO_GPU_H
#define WINDOWSIOS_VIRTIO_GPU_H

#include "fb_display.h"
#include "virtio.h"

/* Single-head, software-rendered 2D display. */
HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display);

#endif
