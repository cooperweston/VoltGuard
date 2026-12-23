# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `1.3.x` | Yes |
| `< 1.3.0` | No |

Security fixes are released on the latest `1.3.x` release line. Please upgrade before reporting issues when possible.

## Reporting a Vulnerability

Do **not** open a public GitHub issue for security vulnerabilities.

Please report suspected vulnerabilities privately using **GitHub Private Vulnerability Reporting** on `cooperweston/VoltGuard`:

1. Open the repository **Security** tab.
2. Select **Advisories** → **Report a vulnerability**.
3. Include affected version(s), macOS version and Mac model/architecture, reproduction steps, and potential impact.

Response targets:

- **Initial acknowledgment:** within 7 days.
- **Triage and remediation plan:** within 14 days for confirmed issues.
- **Coordinated disclosure:** once a patched release is available.

## Security Architecture

VoltGuard uses a privileged background daemon (`voltguardd`) to write hardware charging controls via AppleSMC while keeping the menu bar app (`VoltGuardApp`) and CLI (`voltguard`) unprivileged:

- **IPC authorization:** The daemon listens on `/var/run/voltguard.sock` and checks peer credentials via `getpeereid`. Mutating commands are restricted to `root`, the active `/dev/console` user, or members of the `admin` group (`gid 80`).
- **Safe hardware writes:** Every charge-limit write and adapter-cutoff clear/reset is readback-verified against hardware. Sleep/wake hooks (`PowerWatcher`) clear adapter cutoff before sleep and before shutdown.
- **Least-privilege update & install path:**
  - Both in-app updates and `voltguard update` download only from `https://github.com/cooperweston/VoltGuard/releases/download/<tag>/`, require an exact single SHA-256 manifest match in `SHA256SUMS.txt`, verify package signature status (accepting macOS `pkgutil` exit code `1` only for valid unsigned packages when unpinned, rejecting unreadable/corrupt/invalid/expired/revoked packages, and enforcing the pinned Developer ID Team ID when the installed app or CLI is Developer ID–signed) before prompting for administrator privileges, and re-verify the package inside a root-owned temporary directory before running `installer`. `voltguard update --from-source` clones the resolved release tag (never mutable `main`) and requires `--force` when the current installation is pinned to a Developer ID Team ID.
  - Release installers (`scripts/remote-install.sh`) restrict downloaded asset URLs to the repository's GitHub Releases download path and re-verify archive checksums inside a root-owned staging directory before extraction.
  - Pull request CI runs read-only (`contents: read`, `persist-credentials: false`) and never pushes commits from untrusted branches.
- **No telemetry:** VoltGuard sends no usage analytics. Optional update checks contact the GitHub Releases API only.

## Code Signing & Notarization Status

Release packages are built from source on GitHub Actions. When Developer ID certificates and App Store Connect notarization credentials are configured in repository secrets, CI signs `VoltGuard.app`, `voltguardd`, `voltguard`, and the `.pkg` installer, notarizes and staples the `.pkg`, and publishes `Signed and notarized` status in release notes. Otherwise, packages are **ad-hoc signed / unsigned**, and Gatekeeper may require manual approval under **System Settings → Privacy & Security**.

### Roadmap

- Enable Developer ID Application and Installer signing with notarization on all official releases.
- Pin the official Team ID in released binaries once Developer ID signing is active so updates reject unsigned or mismatched-signer packages by default.
