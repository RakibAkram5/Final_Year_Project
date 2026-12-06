# TaleemPlus — Complete Feature Audit (2026-12-06)

Read-only audit of `main` at `62106af`. No code, packages, database records or deployments were changed.

## How each finding was verified

| Tag | Meaning |
|---|---|
| **C** | Code inspection only |
| **L** | Local runtime: automated tests run today on this machine (backend Jest against a throwaway PostgreSQL 18 database migrated from the Prisma migrations; Flutter widget tests with recorded API fixtures; ML pytest) |
| **P** | Production check today without logging in: `https://taleemplus.vercel.app`, `https://taleemplus-111.netlify.app`, `https://final-year-project-flax-two.vercel.app` |

**Could not be done:** any logged-in production flow, and any production database count or live model-metric read. Both read attempts were refused by the permission classifier. No physical Android device was available. The Chrome extension was not connected. So every "works in production" statement below is **NOT VERIFIED** unless it carries a **P** tag.

### Runtime evidence gathered today
- Backend Jest: **28 suites, 202/202 passed (L)**
- Flutter: `flutter analyze` clean, **146/146 tests passed (L)**, including the layout test on 12 screen sizes and themes
- ML pytest: **56/56 passed (L)**
- Route check: **121 client API calls, 0 without a backend route (L)**
- Express app enumerated locally with placeholder configuration: **148 `/api/v2` routes (L)**
- Production, unauthenticated **(P)**:
  - `GET /api/v2/version` → 200
  - `/health` → 200, and ML `/health` → 200
  - admin routes → 401 without a token
  - The production backend deployment `taleemplus-hgngmg9ta` was built from `main@62106af` (Vercel API)
  - The Netlify `main.dart.js` is byte-identical to the local build of `62106af`
  - The live CSP allows the Tesseract.js script, worker and language data
- Production environment variable **names** (`vercel env ls`, no values) **(P)**:
  - `ML_SERVICE_URL`, `ML_INTERNAL_TOKEN`, `BLOB_READ_WRITE_TOKEN` and the database variables are set
  - **`AI_API_KEY` / `AI_GATEWAY_API_KEY` are NOT set**

---

## 1. Feature status table

Status words: IMPLEMENTED, PARTIALLY IMPLEMENTED, UI ONLY, NOT IMPLEMENTED, BROKEN, NOT VERIFIED.

"IMPLEMENTED" is given only where a local runtime test exercises the workflow. Production behaviour of every row is NOT VERIFIED unless the row says **P**.

### Admin / owner portal
| Feature | Status | Evidence | Frontend | Backend / API | DB models |
|---|---|---|---|---|---|
| Academy setup and joining code | IMPLEMENTED (L) | `auth.test.js`, `contract.test.js` | `lib/features/auth/*` | `POST /auth/register-admin`, `GET /auth/academy-lookup`, `POST /auth/register-user`, `PUT /auth/academy` | `Academy`, `User` |
| User approvals | IMPLEMENTED (L) | contract tests | `admin/approval_requests_screen.dart` | `GET /users/pending`, `PUT /users/:id/approve`, `PUT /users/:id/reject` | `User.accountStatus` |
| Classes and sections | IMPLEMENTED (L) | contract tests, layout test | `admin/class_management_screen.dart`, `class_sections_screen.dart` | `/classes*`, `/class-sections*` (CRUD + enrol) | `Class`, `ClassSection`, `ClassSectionEnrollment`, `StudentEnrollment` |
| Timetable | IMPLEMENTED (L) | contract tests | `admin/screens/timetable_management_screen.dart` | `/timetable` CRUD | `TimetableSlot` |
| Fee ledger | IMPLEMENTED (L) | contract tests | `admin/fee_ledger_screen.dart` | `GET /fees/challans`, `GET /fees/ledger/stats`, `PUT /fees/challans/:id/pay` | `FeeChallan` |
| Bulk challans | IMPLEMENTED (L) | `feeBulkGenerate.contract.test.js` | `admin/screens/challan_generation_screen.dart` | `POST /fees/challans/generate` | `FeeChallan` (unique academy+student+period) |
| Payment proof review | IMPLEMENTED (L) | contract tests | admin + parent screens | `/fees/challans/:id/proof`, `/fees/payment-proofs/*` | `FeePaymentProof` |
| Academy branding | IMPLEMENTED (L) | `branding.contract.test.js` | `admin/screens/academy_branding_screen.dart` | `GET/PUT /academy/branding`, `/academy/branding/public` | `Academy` |
| Student / teacher / parent management | IMPLEMENTED (L) | contract tests, `securityRegressions` | `admin/user_management_screen.dart`, `parent_link_requests_screen.dart` | `/users/create`, `/users/:id`, `deactivate`/`reactivate`, `/users/link-child`, `/users/link-requests` | `User`, `ParentStudent`, `ParentLinkRequest` |
| AI Insights dashboard (redesigned today) | IMPLEMENTED (L), deployed (P), logged-in view NOT VERIFIED | `insights.contract.test.js`, `ai_insights_test.dart` | `admin/admin_ai_prediction_screen.dart`, `admin/insights/*` | `/admin/ml/insights*` | marks, attendance, challans |

### Teacher portal
| Feature | Status | Evidence | Frontend | Backend / API |
|---|---|---|---|---|
| Attendance: Present, Absent, Late, **Leave** | IMPLEMENTED (L) | enum `AttendanceStatus {PRESENT, ABSENT, LATE, LEAVE}`; UI option at `attendance_marking_screen.dart:271` | `teacher/attendance_marking_screen.dart` | `POST /attendance/mark`, `GET /attendance/class`, `GET /attendance/student/:id` |
| Notes / resources | IMPLEMENTED (L) | contract tests | classroom screens, OCR publish | `/resources` CRUD |
| Assignments and submissions | IMPLEMENTED (L) | `files.contract.test.js`, layout tests | `shared` assignment screens | `/assignments*`, `/files*` (Vercel Blob) |
| Marks entry (roll-number based) | IMPLEMENTED (L) | contract tests | `quiz/screens/*` | `POST /quizzes/marks`, `GET /quizzes/marks/*` |
| AI grading (Smart Grader) | **PARTIALLY IMPLEMENTED (mobile), BROKEN on web (C)** | see §2.2 | `quiz/screens/ai_paper_grader_screen.dart` | none (on-device) |
| AI test paper generation | **PARTIALLY IMPLEMENTED** | see §2.1 | `quiz/screens/exam_paper_generator_screen.dart` | `POST /quizzes/ai-generate` (returns 501 in production, no key) |
| Student queries | IMPLEMENTED (C, route-checked L) | `classroom_service.dart` → `/queries` | classroom screens | `GET/POST /queries`, `PUT /queries/:id/answer` |

### Student portal
| Feature | Status | Evidence | Frontend | Backend / API |
|---|---|---|---|---|
| Dashboard, timetable | IMPLEMENTED (L) | layout tests | `student/*`, `MyTimetableScreen` | `/timetable`, `/classes` |
| Attendance history | IMPLEMENTED (L) | layout test, `studentAccess.test.js` | `StudentAttendanceScreen` | `GET /attendance/student/:id` |
| Online tests | IMPLEMENTED (L) | `quizAttempt.contract.test.js`: MCQs server-graded, one submission per student, answers hidden until submit | `OnlineTestsScreen`, `TakeQuizScreen`, `SubmissionReviewScreen` | `/quizzes/:id/attempt*`, `/quizzes/:id/submissions*` |
| Result cards | IMPLEMENTED (L) | layout tests | `StudentTestReportScreen` | `GET /quizzes/marks/student/:id` |
| Performance analytics | IMPLEMENTED (L) | layout test | `StudentProgressChartScreen` (fl_chart) | marks API |
| AI notes summarizer | **PARTIALLY IMPLEMENTED (mobile), BROKEN on web (C)** | see §2.4 | `student/screens/ai_summarizer_screen.dart` | none (on-device) |

### Parent portal
| Feature | Status | Evidence | Frontend | Backend / API |
|---|---|---|---|---|
| Linked children (admin-approved requests) | IMPLEMENTED (L) | `parentLinkRequest`/`parentPortal` contract tests (parents see only linked children) | `parent/*` | `/users/link-requests*`, `/auth/me` |
| Attendance and results | IMPLEMENTED (L) | `parentPortal.contract.test.js` | `child_overview_screen.dart` | attendance / marks APIs (scoped by `studentAccess.js`) |
| Fee challan as PDF | IMPLEMENTED (C, L-adjacent) | `widgets/challan_actions.dart` → `ChallanPdfService.download/print/share` used by `student_challan_screen.dart`; **no test covers PDF bytes** | `parent/screens/student_challan_screen.dart`, `all_challans_screen.dart` | `GET /fees/challans/student/:id` |
| Payment status and proof upload | IMPLEMENTED (L) | `location_payment_ui_test.dart` (bank/IBAN), contract tests | same | `/fees/challans/:id/proof` |
| Announcements | IMPLEMENTED (L) | contract + layout tests | `ViewAnnouncementsScreen` | `/announcements` |

---

## 2. The six AI-powered features

### 2.1 AI Exam Paper Generator — PARTIALLY IMPLEMENTED (no LLM in production)

- **Frontend:** `lib/features/quiz/screens/exam_paper_generator_screen.dart`, `lib/logic/exam_paper_generator.dart`, `lib/data/exam/curriculum_bank.dart`, `lib/data/remote/pdf_generator_service.dart`
- **Backend:** `POST /api/v2/quizzes/ai-generate` (`quizController.js:300`), `src/services/aiQuestionService.js`. This is an OpenAI-compatible Chat Completions client using the Vercel AI Gateway, model `anthropic/claude-sonnet-5-5`.
- **Algorithm actually used in production:** offline and hybrid:
  - TextRank over pasted or scanned source text, for short and long questions and simple definition MCQs;
  - topped up from a **hand-written curriculum bank of 64 items**, filtered by subject, chapters and difficulty.
- **Why there's no LLM in production:** the backend only enables the LLM when `AI_API_KEY`/`AI_GATEWAY_API_KEY` is set. **Neither exists in production (P)**, so the endpoint returns 501 and the client silently falls back to the offline generator (`quiz_service.dart:55-90`).
- **Selections work:** subject, chapters, difficulty, MCQ/short/long counts, attempt-any rules.
- **Language:** English/Urdu can be chosen, but the bundled PDF fonts can't render Urdu glyphs. The UI warns about this itself (line 397).
- **Document upload:** only a single camera or gallery **image**, read with ML Kit (`exam_paper_generator_screen.dart:245`). There's **no PDF upload** in the generator, although the OCR module already rasterises PDFs. On web this image path has the same ML Kit/`dart:io` problem as §2.2.
- **Output:** printable and downloadable student paper plus answer key, tested in `exam_paper_generator_test.dart` and `exam_paper_pdf_test.dart` **(L)**.
- **Missing:**
  - a production LLM;
  - PDF/document intake in the generator;
  - Urdu font;
  - web image OCR.
- **Fixes:**
  1. Either set `AI_API_KEY` on the Vercel project `srs-matrix/taleemplus` (your decision: cost and data policy), or describe the feature as an "offline smart generator".
  2. In `exam_paper_generator_screen.dart:230-262`, use `createPlatformOcrEngine()` from `lib/features/ocr/engine/ocr_engine.dart` and add PDF intake through `lib/features/ocr/services/pdf_rasterizer.dart`.
  3. Bundle an Urdu font (Noto Nastaliq Urdu) in `pdf_generator_service.dart`.

### 2.2 AI Smart Grader — PARTIALLY IMPLEMENTED (mobile), BROKEN on web (C)

- **Frontend:** `lib/features/quiz/screens/ai_paper_grader_screen.dart` (opened from `teacher_quiz_list_screen.dart:450`), `lib/logic/tfidf_grader.dart`. No backend AI. Marks are saved through `POST /quizzes/marks`.
- **Algorithm:** ML Kit on-device OCR of a **camera photo**, then **TF-IDF-weighted cosine similarity** between the recognised text and the question's teacher-entered `gradingKeywords`. The quiz's own keyword lists form the corpus.
  - Suggested mark = question marks × similarity.
  - The teacher can edit the mark (dialog at lines 370-381) before saving.
  - The code's own comment says it is lexical, not semantic, and must not replace teacher review.
  - **No trained model or LLM is involved.**
- **Web:**
  - It calls `TextRecognizer()` and `InputImage.fromFile(File(img.path))` (lines 423-425) with **no `kIsWeb` branch**.
  - ML Kit has no web implementation, and `dart:io File` is unsupported on web.
  - The production deployment is Flutter **web** on Netlify, so the grader fails there. This is a code-inspection conclusion; I didn't run it in a browser.
- **Answer key:** keyword lists only, not a full model answer. No per-question feedback text is generated.
- **Tests:** `TfIdfGrader` has unit tests in `core_logic_test.dart` **(L)**. The screen and its OCR path have **no tests**.
- **Fixes:**
  - Replace the direct ML Kit call with `createPlatformOcrEngine()`, which gives Tesseract.js on web.
  - Allow gallery/PDF input.
  - Add a widget test with a fake OCR engine.

### 2.3 OCR Document Scanner — IMPLEMENTED (C), runtime NOT VERIFIED

- **Frontend:** `lib/features/ocr/*`:
  - `engine/ocr_engine_io.dart`: ML Kit on mobile;
  - `engine/ocr_engine_web.dart`: Tesseract.js 5.1.1 from jsdelivr, with `eng`/`urd`;
  - `services/pdf_rasterizer.dart`: PDF pages to PNG through `printing`;
  - `ocr_capture_controller.dart`;
  - `ocr_publish_service.dart`: publishes to class resources.
- **Backend:** `/api/v2/ocr` CRUD (`ocrController.js`), table `OcrDocument`. Publishing goes to `/resources`.
- **Production:** the CSP allows the Tesseract script, worker and tessdata hosts **(P)**.
- **Gaps:**
  - There are no automated tests for `OcrCaptureController`, `PdfRasterizer` or either engine.
  - OCR quality on real handwriting is not verified.
- **Fix:** add unit tests with a fake engine and a 2-page PDF fixture.

### 2.4 AI Notes Summarizer — PARTIALLY IMPLEMENTED (mobile), BROKEN on web (C)

- **Frontend:** `lib/features/student/screens/ai_summarizer_screen.dart`, `lib/logic/text_rank_summarizer.dart`
- **Algorithm:** ML Kit OCR of a camera or gallery image, then **TextRank** extractive summarization (Mihalcea & Tarau 2004; sentence-overlap graph with PageRank iteration), top 6 sentences. Unsupervised and offline. Unit-tested in `core_logic_test.dart` **(L)**.
- **Web:** `File(pickedFile.path)` (line 49) and ML Kit, with no web branch, so it is broken on web (same reasoning as §2.2).
- **Input limits:**
  - images only: no PDF, no paste/type input;
  - the ML Kit Latin recognizer is built for printed text, so handwriting support is **not verified** and is likely weak.
- **Fixes:**
  - Use `createPlatformOcrEngine()` and `PdfRasterizer`.
  - Add a text-input mode.
  - Don't claim handwritten support until it has been tested.

### 2.5 Student Success Screening — IMPLEMENTED (L), production data view NOT VERIFIED

- **Backend:** `src/services/insightsService.js`, `src/controllers/insightsController.js` (today's PR #7), plus the existing `/admin/ml/analytics`. ML service: `ml_service/app/training/pipeline.py`, `app/data/extractor.py`.
- **Frontend:** `admin_ai_prediction_screen.dart`, `admin/insights/student_risk_screen.dart`, `student_risk_detail_screen.dart`
- **What it is:** a **rule-based** early-warning classification:
  - High: average below 40%, attendance below 60%, or both an academic and an attendance concern;
  - Medium: one concern;
  - Low: none.

  It uses real marks and attendance from PostgreSQL. It can add an optional **forecast from the performance regression model**.
  - The regression model is gradient boosting. Recorded validation: MAE 6.97, RMSE 9.42, R² 0.664 for version `v20261114T055153Z-666eb62d` (source: `FINAL_SUBMISSION_REPORT.md` §7; **not re-read live**).
  - The risk classification itself is **not a trained classifier**, so it has no "accuracy" figure.
- **Database integration:** verified against a real PostgreSQL database locally **(L)**, including academy isolation. Production rendering with real data is **NOT VERIFIED** (login blocked).
- **Caveats:**
  - Models were trained on the **seeded synthetic demo academy** (`extraInfo='demo-seed-2026-11-ml'`), so their metrics describe demo data, not real school behaviour.
  - The risk thresholds have not been calibrated on real data.

### 2.6 Fee Payment Risk Model — IMPLEMENTED (L), live metrics NOT VERIFIED

- **ML service:**
  - training: `pipeline.py`. Candidate models: logistic regression, random forest and gradient boosting, all class-balanced. Validation is one chronological holdout. The model with the best ROC-AUC is kept, and it is promoted only if ROC-AUC ≥ 0.60 and F1 > 0.
  - features: `extractor.py`: attendance %, prior late count, average delay, consistency, outstanding balance. Leakage guards: only data from before the issue date, and no current-bill fine.
  - inference: `POST /predict/fee-risk/batch` (`main.py`).
  - model storage: artifacts are persisted to Hugging Face Hub repo `Rakib192/taleemplus-ml-artifacts`. Hugging Face is used for storage only, not for inference.
- **Backend inference:** `mlFeatureService.buildFeeFeatures`. Today's fix makes these features match training: whole days, no fine, open bills only.
- **Classification:** probability ≥ 0.7 is High, ≥ 0.4 Medium, otherwise Low. The probabilities are **not calibrated** (class-balanced weights), so the admin UI now shows bands only.
- **Recorded metrics** (`FINAL_SUBMISSION_REPORT.md` §7, version `v20261114T055141Z-48f52366`, logistic regression): **ROC-AUC 0.677, F1 0.612**. Precision and recall are **not recorded anywhere in the repository**.
- **Live metrics:** the read of the current production model status was refused, so the **live version and metrics are NOT VERIFIED**. The ML Monitor cron can retrain when data changes, so the live version may differ.
- **Fix:** add the full metric set (precision, recall, ROC-AUC, F1, holdout size, class balance, model version) to a versioned evaluation file. `ml_service` can write it to `metrics.json` with each model, and the report should cite it.

---

## 3. Technical verification summary

| Area | Finding |
|---|---|
| Authentication | JWT access + hashed refresh tokens, rate-limited auth routes. Tests: `auth.test.js`, `refreshTokenHash.test.js`, `rateLimit.test.js` **(L)**. |
| Role-based access | `roleMiddleware.js` plus tenant scoping by `req.academyId`. Tests: `roleMiddleware.test.js`, `securityRegressions`, `studentAccess.test.js`, insights isolation tests **(L)**. Admin routes return 401 without a token **(P)**. |
| Database | Prisma, 27 models, migrations applied locally from scratch **(L)**. `prisma migrate diff` against production not re-run today. |
| PDF generation | Exam paper and answer key: tested **(L)**. Class report PDF: tested **(L)**. Challan PDF: **no test**. |
| PDF upload | OCR module rasterises PDFs (C, untested). File uploads go to Vercel Blob `/files` (tested **L**). |
| Hugging Face | Artifact persistence only (`ml_service/app/artifact_store.py`). `ml_service/hf_space/` is an alternative deployment target. |
| `ml_models` asset folder | `assets/ml_models/placeholder.txt` only. No on-device ML model ships in the app; ML Kit models come from Google Play services. |
| Production config | API origin is proxied by Netlify (`netlify.toml`) **(P)**. ML wiring variables set **(P)**. LLM key absent **(P)**. |
| Test coverage gaps | Smart Grader screen, Summarizer OCR path, OCR controller/rasterizer, challan PDF. No end-to-end tests against production. `integration_test/` holds only `example_test.dart`. |

---

## 4. Missing features
1. **LLM-based exam generation in production:** no API key configured.
2. **PDF/document upload in the Exam Paper Generator:** image only.
3. **Urdu rendering in generated PDFs.**
4. **Smart Grader: semantic evaluation against a full answer key.** Currently keyword TF-IDF only. Also missing: gallery/PDF input, a batch of answer sheets per student, generated feedback text.
5. **Summarizer:** PDF input, typed/pasted text input, verified handwriting support.
6. **A recorded evaluation report** with precision, recall and the model version used for any published metric.
7. **Automated tests** for the grader screen, OCR pipeline and challan PDF.

## 5. Broken functionality
| Item | Platform | Evidence | Fix |
|---|---|---|---|
| AI Smart Grader OCR | Web (the deployed client) | `ai_paper_grader_screen.dart:423-425`: ML Kit + `dart:io File`, no `kIsWeb` branch (C) | Use `createPlatformOcrEngine()` |
| AI Notes Summarizer OCR | Web | `ai_summarizer_screen.dart:49` and the ML Kit call (C) | Same |
| Exam generator "scan into source material" | Web | `exam_paper_generator_screen.dart:245-247` (C) | Same |

These are code-inspection conclusions. I couldn't confirm them in a browser (Chrome extension not connected). On Android, all three are **NOT VERIFIED** (no device).

Not broken, but data-quality issues already recorded in production:
- 13 seeded challans have `paidAt` before `issueDate`;
- 2 challans have due date equal to issue date;
- there is a duplicate empty academy "kips".

---

## 6. Poster accuracy assessment

**The poster file itself is not in the repository**, so I couldn't compare its exact wording. The statistics below are the ones you listed. None of them could be checked live, because the database and ML-status reads were refused. Each is compared with the last recorded evidence (the seed log and `FINAL_SUBMISSION_REPORT.md`, both 2026-11-14).

| Poster claim | Recorded evidence | Assessment |
|---|---|---|
| 200 students | Seed totals: 200 students | Consistent with the seed; **NOT VERIFIED live**. These are synthetic demo students. |
| 20 teachers | Seed totals: 20 teachers | Consistent; **NOT VERIFIED live**. |
| 119 parents | Seed totals: **120** parents | **Mismatch by 1.** Possibly a filter such as active-only, but no evidence. |
| 602 fee records | Seed totals: **644** challans | **Mismatch.** No recorded count of 602 exists. |
| ROC-AUC 0.68 | 0.677 (fee model, demo data) | Consistent when rounded; live version NOT VERIFIED. |
| F1 0.61 | 0.612 | Consistent when rounded. |
| Precision 0.54 | **No record** | **Unsupported.** It is arithmetically compatible with F1 (2·0.54·0.71/1.25 ≈ 0.613), but that is not evidence. |
| Recall 0.71 | **No record** | **Unsupported**, as above. |

Feature claims to word carefully on the poster:
- "AI Exam Paper Generator": production uses an offline TextRank and curriculum-bank generator, not an LLM.
- "AI Smart Grader": keyword TF-IDF similarity with teacher review; mobile only at present.
- "AI Notes Summarizer": extractive TextRank; mobile only; handwriting unverified.
- Model metrics: say "on synthetic demo data, single chronological holdout".
- "Student Success Screening": rule-based screening plus an optional regression forecast, not a trained risk classifier.

To make the poster defensible, run read-only counts on production and export the live model's metrics. Then cite the date and model version on the poster.

---

## 7. Prioritised roadmap

| Priority | Item | Files |
|---|---|---|
| **P0** | Fix web OCR in the Grader, Summarizer and Generator scan (one shared change) | `quiz/screens/ai_paper_grader_screen.dart`, `student/screens/ai_summarizer_screen.dart`, `quiz/screens/exam_paper_generator_screen.dart` → `features/ocr/engine/ocr_engine.dart` |
| **P0** | Make the poster's numbers evidence-backed: read-only production counts, plus a versioned metrics export with precision and recall | `ml_service/app/training/pipeline.py` (write the metrics file), `ml_service/app/main.py` (`/models/metrics` already exists) |
| **P0** | Decide on the LLM: configure `AI_API_KEY` or relabel the generator as offline | Vercel project `srs-matrix/taleemplus` environment; `exam_paper_generator_screen.dart` copy |
| **P0** | Logged-in production smoke test of all four portals | you, or allow a test login / connect Chrome |
| P1 | PDF intake for the Generator and Summarizer; text-input mode for the Summarizer | same screens + `ocr/services/pdf_rasterizer.dart` |
| P1 | Tests: OCR controller, rasterizer, grader screen with a fake engine, challan PDF bytes | `test/` |
| P1 | Urdu font for exam PDFs | `data/remote/pdf_generator_service.dart`, `pubspec.yaml` assets |
| P2 | Grader: model-answer comparison (an LLM when a key exists, else TF-IDF), generated feedback, batch per student | `logic/tfidf_grader.dart`, backend endpoint |
| P2 | Calibrate risk thresholds and retrain on real (non-demo) records once available; clean the 15 anomalous challans and the duplicate academy (needs your approval) | `insightsService.js` `RULES`; production data |
| P2 | Real `integration_test/` flows per role | `integration_test/` |
