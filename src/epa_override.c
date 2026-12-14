/*
 * epa_override.c — LD_PRELOAD interposition for Citrix EPA on Linux
 *
 * Overrides evaluate_scan() in libepalib.so so that every EPA scan
 * (opswat, epafactory, or unknown vendor) returns 0 (pass) instead
 * of 2 (not performed).
 *
 * Build:  gcc -shared -fPIC -o epa_override.so epa_override.c
 * Usage:  LD_PRELOAD=./epa_override.so /opt/Citrix/Browser-EPA/nsgcepa "$@"
 */

int evaluate_scan(void) {
    return 0;
}
