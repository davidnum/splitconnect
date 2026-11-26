#ifndef SC_SHIM_H
#define SC_SHIM_H

#include <openconnect.h>

typedef void (*sc_log_fn)(void *privdata, int level, const char *message);

void sc_set_log_handler(sc_log_fn handler);

struct openconnect_info *sc_vpninfo_new(const char *useragent,
                                         openconnect_validate_peer_cert_vfn validate_peer_cert,
                                         openconnect_process_auth_form_vfn process_auth_form,
                                         void *privdata);

int sc_send_command(int fd, char command);

#endif
