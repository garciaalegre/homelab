# Privacy policy — homelab-backup OAuth client

The Google OAuth client "homelab-backup" is used by a single person to let
their own home server upload **encrypted backups** (restic, via rclone) to
**their own Google Drive** account.

- Scope requested: `https://www.googleapis.com/auth/drive.file` — access only
  to the files this client creates. It cannot see any other file in the
  Drive.
- Data is encrypted on the server before upload; Google, and anyone else
  with access to the Drive, only sees encrypted blobs.
- No data from any other user is requested, collected, stored or shared.
  The client is not offered to third parties.

Contact: through the GitHub repository's issues.
