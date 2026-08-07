# Decision ID migration

Replace numbered decision directories such as `0042-cache-policy` with
timestamp-based IDs in the next release.

Constraints:

- Existing documentation links must keep working.
- The script must support macOS Bash 3.2.
- Users may have hundreds of existing decision directories.
- The release cannot include a separate migration command.

The current plan changes the naming code and does not read or redirect old IDs.
