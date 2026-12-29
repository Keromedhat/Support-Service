# Edge Functions

## `staff-admin` — إنشاء الحسابات وإدارتها

الدالة دي هي اللي بتنشئ حسابات الدخول وتغيّر كلمة السر وتوقف الحساب. **مفتاح الخدمة (service role) بيتحط هنا كـ secret على Supabase، ومش بيوصل للمتصفح أبداً.** وكل نداء بيتأكد الأول إن اللي بينادي **مدير** — بالتوكن بتاعه هو (الدالة بتسأل قاعدة البيانات `api.me`)، يعني حتى لو حد نادى الدالة من بره الموقع بغير صلاحية، هتترفض.

### التنصيب (مرة واحدة)

```bash
supabase functions deploy staff-admin --project-ref <project-ref>
supabase secrets set --project-ref <project-ref> \
  SUPABASE_SERVICE_ROLE_KEY=<service-role-key>
```

`SUPABASE_URL` و`SUPABASE_ANON_KEY` بيوفرهم Supabase للدالة تلقائياً. مفتاح الخدمة موجود في
Project Settings → API → `service_role` — **متتحطش في `.env` بتاع التطبيق ولا في الكود.**

### اللي بتعمله

| action | بيعمل إيه |
|---|---|
| `create` | ينشئ حساب دخول بإيميل وكلمة سر مؤقتة + صف في `sst.support_team` + الدور اللي المدير اختاره. لو الإيميل مرفوض بيرجع كود عربي مفهوم. |
| `reset` | كلمة سر مؤقتة جديدة للحساب. |
| `link` | رابط تعيين كلمة سر (يُسلَّم يدوياً) — للحالة اللي SMTP لسه مش متظبط. |
| `disable` / `enable` | إيقاف/تفعيل: الحساب الموقوف بيتعمله ban في Supabase Auth (مش يقدر يسجّل دخول أصلاً) + `is_active=false` في الجدول. |
| `set_role` | تغيير دور الحساب (خدمة / مركز / الاتنين / مدير). |

### ملاحظة عن الإيميل

لو المشروع لسه مش متظبط SMTP، Supabase مش هيبعت إيميلات (لا الدعوة ولا استعادة كلمة السر).
الدالة بترجع `set_password_link` في الحالة دي، والمدير يقدر ينسخه ويسلّمه للموظف. ولما تظبط SMTP
(Project Settings → Authentication → SMTP) الإيميلات تبتدي تشتغل من غير أي تغيير في الكود.

---

## `course-assistant` — المساعد الأكاديمي في موقع الكورسات

الزائر مش داخل بحساب، فالدالة دي مفتوحة (Verify JWT مقفول). هي بتقرأ **بمفتاح القراءة العام بس**،
ومن `api` بس: `api.public_courses` (نفس الـ view اللي الموقع بيقرأ منه) و`api.public_site_info`
(اسم المركز وبيانات التواصل وجملة الحجز). مفيش أي جدول فيه بيانات ناس.

### التنصيب

```bash
supabase functions deploy course-assistant --no-verify-jwt
# اختياري: مفتاح الـ AI (من غيره كل الأسئلة الفعلية بتترد من الداتا)
supabase secrets set GEMINI_API_KEY=<key> [LLM_MODEL=gemini-3.5-flash-lite] [LLM_URL=<openai-compatible-url>]
```

**لازم** `--no-verify-jwt` (أو قفل Verify JWT من Details) — الزائر مالوش توكن.

### اللي بترجعه

- `GET` → `{ ok, courses: [...], contact: {...} }` — قايمة الكورسات للويدجت + بيانات التواصل.
- `POST { question, course_id, session_id }` → `{ ok, source, answer, quick, contact }`، و`source` واحد من
  `db` (قالب من الداتا) / `llm` / `fallback` / `rate_limit`.

### الأمان

- السعر والتاريخ والأماكن بعدد المحاضرات كلهم قوالب من الداتا — مفيش LLM فيهم.
- لو الـ LLM كتب رقم مش موجود في البيانات، الرد بيترفض كله ويرجع القالب.
- حد الرسايل ٢٠ رسالة / ١٠ دقايق لنفس الزائر (في ذاكرة الدالة).
- الحجز مش من الموقع: الرد بيقول الحجز مع المركز وبياخد الرقم من الإعدادات، ومبيكتبش رقم من عنده.
