---
inclusion: always
---
# Product

Pulldown is a native macOS app that copies photos and videos from a USB-connected iPhone to a "Pulldown Library" folder on a Mac or external drive. It records what it copied, lets the user browse the library offline, and frees iPhone space only after verified, confirmed deletion.

Rules that must never be broken:
- Never delete from the iPhone an item whose library copy was not re-read and re-hashed (SHA-256) just before deletion.
- A Live Photo's still, video and edit file are imported, verified and deleted together or not at all.
- Pulldown never changes files under `Originals/` and never uses the network. No telemetry.
- iCloud-only items are skipped and never offered for deletion.

User-facing copy is plain and exact. The strings are listed in `.specship/specs/001-iphone-photo-offload/tasks.md` under Global Constraints.
