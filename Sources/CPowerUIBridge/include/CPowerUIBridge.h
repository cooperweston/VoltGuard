#ifndef CPOWERUI_BRIDGE_H
#define CPOWERUI_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Returns 1 if private PowerUI.framework exposes PowerUISmartChargeClient with MCL support.
int vg_powerui_is_supported(void);

/// Returns 1 if the client also responds to `enableMCL:` (macOS 27 extended PowerUI indicator).
int vg_powerui_supports_enable_mcl(void);

/// Populates `limits` with available discrete native charge limits (up to `max_count`).
/// Returns 0 on success, -1 on error (allocating `*err_out`, caller frees with `vg_powerui_free_error`).
int vg_powerui_available_limits(int *limits, int max_count, int *out_count, char **err_out);

/// Reads the current native MCL limit and enabled state.
/// Returns 0 on success, -1 on error.
int vg_powerui_get_limit(int *out_limit, int *out_enabled, char **err_out);

/// Requests a native MCL limit via `setMCLLimit:error:`.
/// Returns 0 on success, -1 on error.
int vg_powerui_set_limit(int limit, char **err_out);

/// Disables the native MCL limit via `disableMCL:`.
/// Returns 0 on success, -1 on error.
int vg_powerui_disable(char **err_out);

/// Frees an error string returned by the functions above.
void vg_powerui_free_error(char *err);

#ifdef __cplusplus
}
#endif

#endif /* CPOWERUI_BRIDGE_H */
