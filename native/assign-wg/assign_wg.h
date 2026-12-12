// Assign's in-app WireGuard loopback responder (native/assign-wg). GPL-3.0-or-later.
#pragma once
#include <stdint.h>

typedef struct AssignWgStats {
  uint8_t running;
  uint64_t handshakes;
  int64_t last_handshake_unix;
  int64_t last_packet_unix;
  uint64_t packets_reflected;
  uint64_t packets_dropped;
  int32_t last_error;
} AssignWgStats;

/// Starts (or keeps) the responder on 127.0.0.1:port. Keys are raw 32-byte X25519 keys.
/// Returns 0 when listening, or a negative errno.
int32_t assign_wg_start(uint16_t port, const uint8_t *private_key, const uint8_t *peer_public_key);
/// Stops the responder thread. Sessions are kept so a restart doesn't force a new handshake.
void assign_wg_stop(void);
void assign_wg_stats(AssignWgStats *out);
