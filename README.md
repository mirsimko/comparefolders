# Folder Compare by Checksums (PowerShell)

A fast, reliable way to **recursively compare two folders** using file checksums.  
Includes optional speed-ups (timestamp skip, head+tail fingerprint), and **parallel hashing** on PowerShell 7+. A small `.bat` wrapper prompts you for the two paths interactively.

> **Tip:** Keep log text ASCII-only to avoid encoding issues in the console.

---

## Requirements

- **PowerShell 7+ (preferred)** for parallel mode (`pwsh`), or Windows PowerShell 5.1 (works, runs sequentially).
- Permissions to read all files in both folders.
- For very large folders, an SSD/NVMe is strongly recommended.

---

## Files

- `Compare-FoldersChecksum.ps1` — the main script.
- `Compare-FoldersChecksum.bat` — optional wrapper that asks for `Path1` and `Path2`, then runs the script with recommended flags.

Place the `.bat` **in the same directory** as the `.ps1` file.

---

## Quick Start

**PowerShell (PS7+ recommended):**
```powershell
# Strict and parallel
pwsh -File .\Compare-FoldersChecksum.ps1 -Path1 "C:\A" -Path2 "D:\B" -Algorithm SHA256 -Parallel -Throttle 4

# Fast and safe (good default)
pwsh -File .\Compare-FoldersChecksum.ps1 -Path1 "C:\A" -Path2 "D:\B" `
  -Algorithm MD5 -UseFingerprint -Parallel -Throttle 4 -Verbose
```

**Batch wrapper:**
```
Double‑click Compare-FoldersChecksum.bat
→ Enter Path1
→ Enter Path2
```
The batch prefers `pwsh` if available; otherwise it falls back to `powershell` (5.1).

---

## Usage (PowerShell script)

```powershell
.\Compare-FoldersChecksum.ps1 -Path1 <folder> -Path2 <folder> [options]
```

### Parameters

| Parameter | Type | Default | Description |
|---|---|---:|---|
| `-Path1` | string (folder) | — | First folder to compare. |
| `-Path2` | string (folder) | — | Second folder to compare. |
| `-Algorithm` | `SHA1`/`SHA256`/`SHA384`/`SHA512`/`MD5` | `SHA256` | Hash algorithm for final equality check. For speed, `MD5` is fine for equality (not for security). |
| `-Include` | string[] | `'*'` | Wildcard filter on **relative paths** to include. |
| `-Exclude` | string[] | — | Wildcard filter on **relative paths** to exclude. |
| `-SkipHashIfTimestampMatches` | switch | off | If **size + LastWriteTimeUtc** match within tolerance, treat as equal without hashing. |
| `-TimestampToleranceSeconds` | int | `2` | Tolerance for timestamp comparison in seconds. |
| `-UseFingerprint` | switch | off | Use a **head+tail byte** fingerprint before hashing. On mismatch/unavailable, a full hash is computed to confirm. |
| `-FingerprintBytes` | int | `65536` | Bytes to read from the head and tail for fingerprinting. Small files are auto‑hashed. |
| `-VerifyAfterFingerprint` | switch | off | If set, still compute a full hash **even when** the fingerprint matches. |
| `-Parallel` | switch | off | Enable parallel processing (PowerShell 7+ only). |
| `-Throttle` | int | CPU count | Max parallel workers for `-Parallel`. |
| `-Quiet` | switch | off | Suppress per‑file logs; show only summary. |
| `-Verbose` | switch | off | Show detailed decisions per file (stage, fallbacks, stats). |
| `-SetExitCode` | switch | off | Exit `0` if identical, `1` otherwise (CI/CD friendly). |

### Output

- Prints a summary and, if differences exist, lists them.
- Returns a PowerShell object with:
  - `Path1`, `Path2`, `Algorithm`, `CheckedFiles`
  - `OnlyInPath1`, `OnlyInPath2` (relative paths)
  - `Differences` (objects with `RelPath`, `Reason`, `Hash1/Hash2` when applicable)
  - `Equal` (boolean)
  - `Stats` (per‑stage counters)

You can capture it:
```powershell
$result = .\Compare-FoldersChecksum.ps1 -Path1 C:\A -Path2 D:\B -Quiet
if (-not $result.Equal) { $result.Differences | Format-Table }
```

---

## Using the `.bat` wrapper

`Compare-FoldersChecksum.bat` prompts for `Path1` and `Path2` and runs the `.ps1` with recommended flags:
- Prefers **PowerShell 7** (`pwsh`), else uses **Windows PowerShell** (`powershell`).
- Defaults: `-Algorithm MD5 -UseFingerprint -Parallel -Throttle <CPU count> -Verbose`

**Steps:**
1. Place the `.bat` next to `Compare-FoldersChecksum.ps1`.
2. Double‑click the `.bat` and enter the two folder paths (drag‑and‑drop from Explorer also works).
3. Inspect the console for progress, verbose messages, and the final summary.

To customize defaults, edit the last invocation line in the `.bat` (e.g., change `-Algorithm MD5` to `-Algorithm SHA256`, remove `-Verbose`, etc.).

---

## Examples

```powershell
# Strict SHA256, parallel
pwsh -File .\Compare-FoldersChecksum.ps1 -Path1 "E:\Archive1" -Path2 "F:\Archive2" -Algorithm SHA256 -Parallel -Throttle 6

# Trust timestamps when syncing repeatedly
pwsh -File .\Compare-FoldersChecksum.ps1 -Path1 "C:\A" -Path2 "D:\B" `
  -SkipHashIfTimestampMatches -TimestampToleranceSeconds 2 -UseFingerprint -Algorithm MD5 -Parallel -Throttle 4 -Quiet

# Filter out build artifacts
pwsh -File .\Compare-FoldersChecksum.ps1 -Path1 .\src -Path2 .\backup `
  -Exclude '*\bin\*','*\obj\*','node_modules\*','*.tmp' -Parallel -Throttle 4
```

---

## Performance Tips

- **Use PowerShell 7+** and `-Parallel` (2–8 workers are typical for SSD/NVMe).
- HDDs often do better with **1–2 workers** (`-Throttle 1` or `2`).  
- `-UseFingerprint` reduces full hashing when files are identical.
- Repeated compares benefit from `-SkipHashIfTimestampMatches`.
- Exclude noisy folders (`-Exclude` with `bin/obj/node_modules/tmp` etc.).

---

## Troubleshooting

- **Odd symbols or parser errors** in the console: ensure the script is saved as UTF‑8 and keep log messages ASCII‑only (no smart quotes/long dashes).
- **Fingerprint “diff” but hash equal**: the script always **confirms with a full hash**. See `-Verbose` output and “Detail stats” for counts of fingerprint fallbacks (expected for small files or transient read conditions).
- **No parallelism**: ensure you’re running **PowerShell 7+** (`pwsh`).

---

## Exit Codes (when `-SetExitCode` is used)

- `0` — folders identical (no diffs, and no files only in one path)
- `1` — differences detected (size/hash mismatches or files present only in one folder)

---

## License

MIT.

