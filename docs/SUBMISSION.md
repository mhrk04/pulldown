# Kiroween 2026 submission notes

**Category:** Resurrection
**Repo:** https://github.com/mhrk04/pulldown (AGPL-3.0, `.kiro/` at the root)

## What it is
Pulldown brings back the cable-and-disk way of owning your photos. Plug in the iPhone, copy everything to a drive you control, verify it, and free the phone. It is the old iPhoto and Image Capture workflow, rebuilt for today's HEIC, Live Photos and iCloud-optimized libraries.

## Description (paste into Devpost)
iPhone storage fills up, and cloud storage is a monthly fee for your own photos. Pulldown is a native Mac app that copies photos and videos over USB to a folder on an external drive.
- Each import copies only new items. It remembers what it already copied.
- Every file is read back from the drive and checked with SHA-256 before it counts as copied.
- Live Photos keep their video and edit file together under one name.
- iCloud-only photos are skipped and listed, never deleted.
- Browse and search the library without the iPhone attached.
- "Free Up Space" re-hashes each library file right before deleting from the iPhone, asks once, and warns about iCloud Photos.
- If the cable drops, the import stops cleanly and resumes later.
No network access, no telemetry, no third-party dependencies.

## How to test
Needs a Mac (macOS 14+) with Command Line Tools. No iPhone needed for a trial:
```sh
git clone https://github.com/mhrk04/pulldown && cd pulldown
scripts/install-hooks.sh
scripts/bundle.sh
build/Pulldown.app/Contents/MacOS/Pulldown --fake-device 50 --library ~/Desktop --seed-demo 20
```
With a real iPhone: open `build/Pulldown.app`, choose a library folder, connect the iPhone, tap Trust. See README.

## Demo video outline (under 3 minutes, YouTube, no copyrighted music)
1. 0:00 Problem: full iPhone, scattered copies (10s).
2. 0:10 Choose library on external drive, connect iPhone (20s).
3. 0:30 Import: counts, free-space check, progress, speed (30s). Show unplugging the cable and resuming.
4. 1:10 Browse and search with the iPhone unplugged; Live Photo play (30s).
5. 1:40 Free Up Space: eligible banner, iCloud warning, confirm (30s).
6. 2:10 Kiro: spec, steering, hooks, test-first commit history (40s).
7. 2:50 Repo URL and license.

## Submission form checklist
- [ ] Category: Resurrection
- [ ] GitHub URL, license visible in About
- [ ] YouTube link (public)
- [ ] Text description and Kiro write-up (`docs/KIRO_USAGE.md`)
- [ ] Optional bonuses: blog post (mention Kiroween 2026), Social Blitz post starting with `#KiroweenHackathon26`, Best Demo
- [ ] Submit before Dec 4, 2026, 2:00 pm PT (Dec 5, 6:00 am MYT)
