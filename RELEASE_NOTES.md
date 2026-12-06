# TaleemPlus v1.4.0 — Release notes

**Release date:** 2026-12-06 · **Package ID:** `com.taleemplus.app` · **Version:** 1.4.0 (build 10) · **Production API:** `https://taleemplus.vercel.app/api/v2` · **Web:** https://taleemplus-111.netlify.app

No database migration is required, and existing data is unchanged.

## What's new: real AI in all three tools
The AI runs on the server only. Chat uses Groq `openai/gpt-oss-120b` (Apache-2.0); the key is a server environment variable and never reaches the app.

- **AI Notes Summarizer:** upload a photo, PDF, DOCX or text file. The text is read and cleaned, then checked for readability. The AI writes a short summary, a detailed summary, important points, exam notes, definitions, dates and important questions, each checked against your document. You can copy it, download it as a PDF or regenerate it. Unreadable pages produce a clear message instead of a made-up summary.
- **AI Smart Grader:** each answer gets suggested marks, a verdict, the concepts it got right and the ones it missed, the reasons for the marks, feedback and a confidence level. Low-confidence answers must be marked by the teacher, and nothing is published until the teacher approves every score.
- **AI Test Generator:** builds MCQs (four options, a verified correct answer and an explanation), short questions with answers, and long questions with answers and a marking scheme. Papers come from your uploaded material at the chosen difficulty, and duplicates and off-topic questions are removed.
- **Recommended Actions:** fee cases show challan numbers, and subject cases show the subject teacher.

## Live verification
`scripts/ai-live-check.js` against the real API: summarizer ✔, grader on the OS example (2.5/5, partially correct) ✔, irrelevant answer (0/5) ✔, test paper (3 MCQ + 2 short + 1 long, grounded) ✔.

## Known limitations
- Photo OCR by AI needs Hugging Face credits (`HF_API_TOKEN`). Without them, on-device OCR is used and the app says so.
- Grader confidence is at most "medium" without the Hugging Face similarity check. The teacher approves every score in either case.

---

# TaleemPlus v1.3.0 — Release notes

**Release date:** 2026-12-06 · **Package ID:** `com.taleemplus.app` · **Version:** 1.3.0 (build 9) · **Production API:** `https://taleemplus.vercel.app/api/v2` · **Web:** https://taleemplus-111.netlify.app

Everything since v1.2.0 (including the unreleased 1.2.1 work). No database migration is required, and existing data is unchanged.

## What's new

### AI tools now work in the web app
The AI Smart Grader, the AI Notes Summarizer and the Exam Generator's "scan" called the mobile-only ML Kit, so they failed in the browser. All three now use one cross-platform document reader:
- **images:** ML Kit on Android, Tesseract.js on the web (the web version also reads Urdu);
- **PDF:** pages are rendered and then read with OCR;
- **DOCX:** text is read directly.

### AI Smart Grader
- Answer sheets can come from the camera, an image, a PDF or a DOCX.
- Each answer is compared with the teacher's **answer key** and gets a suggested mark and feedback.
- Uncertain answers are **flagged for review**.
- **Every score needs the teacher's approval**, and a confirmation step comes before marks are published to students and parents.

### AI Notes Summarizer
- Accepts images, PDF and DOCX, with English or Urdu text recognition.
- Produces a **summary, key points and revision questions** taken only from your notes.
- The copy button now actually copies.

### AI Exam Paper Generator
- Upload **PDF, DOCX or images** as source material on any platform.
- **Edit** generated questions (text, options, answer key) before preview, print, download or save.
- **Urdu papers** now render with an Urdu font (Noto Naskh Arabic, SIL OFL) and right-to-left layout.

### Admin AI Insights (redesigned)
- Charts built from real records: performance bands, student risk, monthly progress, previous vs latest assessment, class and subject strength, and fee collection (PKR).
- Recommended actions that name the students they're based on.
- An "Ask about your academy" assistant whose answers are calculated from the database.
- A searchable student-risk list and a per-student detail view.
- Technical ML metrics (ROC-AUC, F1, MAE, model versions and so on) are no longer shown to admins. Reliability is described in plain language instead.
- **Seeded demo students are labelled**, and the screen says how much of the data is demo.

### ML pipeline fixes
- **Fee-risk scoring now matches training:**
  - lateness is counted in calendar days;
  - the current bill's fine is no longer included (it leaked the answer);
  - only students with an open bill are scored.
- Chronological validation splits by share of rows, not by number of dates.
- Model artifacts persist on serverless hosting: a writable Hugging Face cache means models survive redeploys.
- Training now records a Brier score, holdout sizes, the base rate and the share of demo data (these appear after the next retrain).

### Teachers and admins
- Roll-number based marks entry.
- Demo-record labels in user management.

## AI status — please read
- Hugging Face-backed summarization, semantic grading and question generation are **built and deployed but switched off**: no Hugging Face token is configured on the server.
- Until one is approved and configured, the app uses its offline algorithms and labels their results as offline:
  - summaries use TextRank and quote your notes;
  - grading uses keyword matching and always asks for review;
  - questions come from the curriculum bank and your source text.
- No AI output is shown as AI when it isn't.
- The fee-risk and performance models were trained on **seeded demo data**. Treat their forecasts as early-warning hints.

## Post-release server update (2026-12-06)
Backend dependencies were patched after this tag. This is server-side only; no app update is needed.
- **Fixed:** the critical `cross-spawn` and high `zod` and `@vercel/blob` advisories.
- **Remaining:** one moderate `glob` advisory inside `exceljs`'s zip library. Its vulnerable glob path is never called by the app.

## Verification
- **CI on the v1.3.0 tag:**
  - Flutter: `analyze` clean, 157 tests passing;
  - backend: 214 tests passing;
  - ML: 57 tests passing;
  - Android and web release builds succeeded.
- Backend, ML service and web app are all deployed from `573a280`. The live web bundle matches the release build.
- The release APK is signed `CN=TaleemPlus`. Check it against `SHA256SUMS.txt`.
- **Not yet verified:** logged-in end-to-end use of the live site, and the APK on a physical device.

---

# TaleemPlus v1.2.0 — Release notes

**Release date:** 2026-11-13 (built and verified; production rollout pending the owner's approval — see *Rollout order* below)
**Package ID:** `com.taleemplus.app` · **Version:** 1.2.0 (build 7) · **Production API:** `https://taleemplus.vercel.app/api/v2`

## What's new

### Online tests (new)
- Teachers can mark a test **Students attempt this test online** with an optional time limit and deadline. Students see it under **Online Tests**, answer with a question navigator, autosave and a countdown, and confirm before submitting.
- Multiple-choice questions are graded on the server at submission; written answers go to the teacher's **Submissions & grading** screen. The result is published as a normal test mark (visible to the student and linked parents) once every question has a score.
- One attempt per student; a retried submit after a dropped connection never duplicates or regrades; answer keys are never sent before submission.

### Parent → child link requests
- Parents request a link from the app; admins approve or reject from **Parent Approvals**. (Backend + screens shipped in 1.1.x; the production table is created by migration `20261110120000_parent_link_requests`.)

### Academy branding
- Admin **Academy Branding** screen: name, address, phone, contact e-mail and a logo (PNG/JPEG/WebP) shown on the login screen, in every portal and on challan/report PDFs.

### ML analytics dashboard
- Admin **AI Insights → Analytics**: attendance, fee and marks series from the academy's own records, with model predictions when a model is in production. Dates are validated; prediction calls are no longer throttled by the training limiter.

### Fees
- Bulk challan generation runs as **one atomic, duplicate-safe server call per section**; inactive students and students already billed for the month are skipped. Admin print/download of challans with payment status, month, bank details and QR.

### Reliability & security
- Sessions survive the 15-minute access-token lifetime: expired tokens now return 401 and the app refreshes silently (also when returning from the background).
- Parents can no longer list other students through the user directory; teachers can edit only their own announcements and answer only their own classes' questions.
- Content-Security-Policy on the web app; `trust proxy` for correct rate-limit keys; production logs without query strings; `/api/v2/version` reads the real backend version.
- Android release builds are signed with a dedicated release keystore (kept outside the repository); archive name `TaleemPlus-*.apk/.aab`.

### Offline
- The app keeps the last loaded data of every screen and shows it with an **offline banner** when the server is unreachable. Writes are online-only by design — see `KNOWN_LIMITATIONS.md`. (Earlier notes described the app as "offline-first"; that claim is withdrawn.)

## Rollout order (production)
1. `cd taleemplus_backend && DATABASE_URL=<unpooled Neon URL> npx prisma migrate deploy` — applies `20261110120000_parent_link_requests`, `20261110200000_academy_branding`, `20261113120000_quiz_online_attempts` (all additive).
2. `vercel deploy --prod` from the repository root (backend). Deploying before step 1 would break every quiz endpoint (new columns).
3. `flutter build web --release && netlify deploy --prod --dir build/web` (web).
4. Publish the signed Android APK/AAB from `build/app/outputs/` (or tag `v1.2.0` once the `KEYSTORE_*` secrets exist so CI signs them).

## Verification performed (2026-11-13)
Backend Jest 178/178 · route contract 117/117 · Flutter 133/133 (analyzer clean) · ML pytest 55/55 · HTTP smoke 41/41 journeys on a local backend + throwaway PostgreSQL · `flutter build web --release` and signed Android builds succeed.

---

# TaleemPlus v1.1.0 — Production Release

**Release date:** 2026-11-09
**Package ID:** `com.taleemplus.app` · **Production API:** `https://taleemplus.vercel.app/api/v2`

TaleemPlus is an AI-assisted academy-management system (online, with an offline read cache since 1.2.0). The **Android**
app (APK/AAB) and the **Web** app are compiled from the **same Flutter source tree** in
this release, so every feature below is available on both platforms (camera-based OCR
scanning is the one mobile-only enhancement and degrades gracefully to "paste notes" on
the web). The backend is Node/Express on Vercel; the ML service is FastAPI on Render;
data is Neon PostgreSQL.

## Highlights

### Professional AI Exam-Paper Generator
- Generates genuine Pakistani-academy examination papers: full header (academy, subject,
  class, exam type, student/roll/section lines, time allowed, chapters, total marks,
  date, signature), a **Section A MCQ table**, roman-numbered short-question groups with
  "attempt any N" rules, and a **Part II** of long questions — rendered to A4 with page
  numbers, running headers and footer.
- Produces a **separate teacher answer key** (MCQ answers + model answers / marking
  guidelines) that the student paper never exposes.
- **Live marks validation** always prints the computed total, preventing mismatched
  totals. Dynamic configuration of exam type, time, chapters, counts, marks,
  attempt-any, difficulty and language.
- Hybrid engine: offline curriculum bank (Computer Science / Mathematics / English) plus
  scanned or pasted source material, with an **optional** server LLM path that degrades
  gracefully to fully-offline when no key is configured.
- Preview, print, download paper, download answer key, and save to examination history.
- Bundled Noto Sans font for full-Unicode PDFs on both web and Android.

### Automated ML training lifecycle
- Per-academy eligibility monitoring with configurable thresholds (minimum samples,
  new-record retrain trigger, class-imbalance guard); training is never forced.
- 6-hour / daily scheduler with startup catch-up, a shared lock preventing duplicate or
  concurrent training, and basic feature-drift detection.
- New protected `POST /models/monitor` and `GET /models/dashboard` endpoints.

### Durable, safe model persistence
- Hugging Face Hub artifact store with `HF_REPO_ID`/`HF_REPO_TYPE` support,
  upload/download retries with backoff, startup integrity verification, and
  "activate-only-after-successful-upload" (a failed upload reverts the promotion and
  keeps the previous model active).

### Free ML hosting path
- Render Blueprint (`render.yaml`, native Python — no Docker) plus an eligibility-gated
  GitHub Actions monitor (`ml-monitor.yml`). The HF Hub remains the free artifact store.

### Platform & release hardening
- Android `applicationId` set to the Play-Store-valid `com.taleemplus.app`.
- Release builds refuse to silently fall back to a localhost/LAN API; the production API
  origin is injected at build time. Web auto-targets its own origin's `/api/v2`.
- CI builds the signed **APK** and **AAB**, packages the **Web ZIP**, and publishes this
  release with **SHA-256 checksums** for every asset.

## Release assets
| Asset | Purpose |
|---|---|
| `TaleemPlus-v1.1.0-Android.apk` | Universal APK — direct download & sideload install |
| `TaleemPlus-v1.1.0-Android.aab` | App Bundle — Google Play distribution |
| `TaleemPlus-v1.1.0-Web.zip` | Complete deployable static web build (`index.html` at archive root) |
| `SHA256SUMS.txt` | SHA-256 checksums for all assets |

Verify a download with `sha256sum -c SHA256SUMS.txt`.

## Build & deployment notes
- **Android:** built with `--dart-define=API_BASE_URL=https://taleemplus.vercel.app/api/v2`.
- **Web:** served from the Vercel deployment, which hosts the API at the same origin
  (`/api/v2`), so no rebuild is needed if the backend moves with the frontend.
- **ML service env:** `HF_TOKEN`, `HF_REPO_ID`, `HF_REPO_TYPE`, `DATABASE_URL`
  (read-only role), `ML_INTERNAL_TOKEN` — see `ml_service/RENDER_DEPLOYMENT_GUIDE.md`.

## Full change list
See `CHANGELOG.md` → `[1.1.0] — 2026-11-09`.
