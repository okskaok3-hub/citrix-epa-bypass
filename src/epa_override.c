/*
 * epa_override.c — LD_PRELOAD interposition for Citrix EPA on Linux
 *
 * Overrides evaluate_EPA() in libepalib.so to mark every scan as
 * passed (code 0, ASCII '0').
 *
 * Why evaluate_EPA and not evaluate_scan:
 *   evaluate_EPA calls parse_scan() first. For opswat/epafactory scans
 *   parse_scan returns 2, and evaluate_EPA skips evaluate_scan entirely,
 *   writing '2' (not performed) directly. Overriding evaluate_scan via
 *   LD_PRELOAD has no effect because it is never called for those scans.
 *   Overriding evaluate_EPA bypasses both parse_scan and evaluate_scan.
 *
 * Build:  gcc -shared -fPIC -o epa_override.so epa_override.c
 * Usage:  LD_PRELOAD=./epa_override.so /opt/Citrix/Browser-EPA/nsgcepa "$@"
 */

#include <string.h>

/*
 * Original signature (from decompilation):
 *   void evaluate_EPA(const char *scan_expr, char *result,
 *                     int parsed_once, char *tapstr);
 *
 * scan_expr: semicolon-delimited scan expression (e.g. "opswat_x;epafactory_y")
 * result:    output buffer — one ASCII digit per scan, null-terminated
 *
 * We count the scans and write '0' (pass) for each one.
 */
void evaluate_EPA(const char *scan_expr, char *result,
                  int parsed_once, char *tapstr)
{
    int n = 0;
    int len = scan_expr ? (int)strlen(scan_expr) : 0;

    if (len > 0) {
        /* skip trailing semicolons */
        while (len > 0 && scan_expr[len - 1] == ';')
            len--;

        if (len > 0) {
            n = 1;
            for (int i = 0; i < len; i++) {
                if (scan_expr[i] == ';')
                    n++;
            }
        }
    }

    for (int i = 0; i < n; i++)
        result[i] = '0';
    result[n] = '\0';
}
