# Follow-ups

Non-blocking findings recorded during review. None of these block the change that surfaced them.

- **DD-4** (`FOLLOW-UP`, `feat/periphery-derived-data` @ `7e7031c3`) — `XcodeSweep/Storage/XcodeStorage+DerivedData.swift:73`: Deduplicating DerivedData roots by standardized path string can double-count if two configured roots are symlinked or differ only in letter case on a case-insensitive APFS volume. Next action: deduplicate existing roots by filesystem identity (`dev_t`/`ino_t`, as archive discovery already does) while preserving missing-folder and read-error behavior. Does not block: default Periphery cache paths are distinct canonical paths and require manual symlinking or mismatched custom casing to trigger.
