#include "oc_shim.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static sc_log_fn log_handler;

void sc_set_log_handler(sc_log_fn handler)
{
    log_handler = handler;
}

static void sc_progress(void *privdata, int level, const char *fmt, ...)
{
    if (!log_handler)
        return;

    char stack_buffer[1024];
    va_list args;
    va_start(args, fmt);
    int needed = vsnprintf(stack_buffer, sizeof(stack_buffer), fmt, args);
    va_end(args);
    if (needed < 0)
        return;

    if ((size_t)needed < sizeof(stack_buffer)) {
        log_handler(privdata, level, stack_buffer);
        return;
    }

    char *heap_buffer = malloc((size_t)needed + 1);
    if (!heap_buffer)
        return;
    va_start(args, fmt);
    vsnprintf(heap_buffer, (size_t)needed + 1, fmt, args);
    va_end(args);
    log_handler(privdata, level, heap_buffer);
    free(heap_buffer);
}

static int sc_write_new_config(void *privdata, const char *buf, int buflen)
{
    (void)privdata;
    (void)buf;
    (void)buflen;
    return 0;
}

struct openconnect_info *sc_vpninfo_new(const char *useragent,
                                         openconnect_validate_peer_cert_vfn validate_peer_cert,
                                         openconnect_process_auth_form_vfn process_auth_form,
                                         void *privdata)
{
    return openconnect_vpninfo_new(useragent, validate_peer_cert, sc_write_new_config,
                                   process_auth_form, sc_progress, privdata);
}

int sc_send_command(int fd, char command)
{
    return write(fd, &command, 1) == 1 ? 0 : -1;
}
