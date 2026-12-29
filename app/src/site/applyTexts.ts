/* =====================================================================================
   The texts of the course application sheet. Every label, hint and step wording is the
   OLD public site's own (read from its live form, Arabic and English); the error lines
   are ours, written to match its voice, because the old page showed the server's English
   text and this site is Arabic first.
   ===================================================================================== */
export type Bi = { ar: string; en: string };

export const AP = {
  title:        { ar: 'طلب التقديم', en: 'Request to join' },
  stepOf:       { ar: 'الخطوة {n} من 2', en: 'Step {n} of 2' },
  close:        { ar: 'إغلاق', en: 'Close' },
  group:        { ar: 'المجموعة {n}', en: 'Group {n}' },

  /* step 1 */
  firstQ:       { ar: 'هل هذه أول مرة تقدّم معنا؟', en: 'Is this your first request with us?' },
  firstHint:    { ar: 'اختر الحالة المناسبة لك للمتابعة في تعبئة طلب التقديم.', en: 'Choose what fits you to go on with the request.' },
  newTitle:     { ar: 'أول مرة أقدّم', en: 'My first time' },
  newSub:       { ar: 'سجّل بياناتك الشخصية للانضمام إلى الدورة.', en: 'Write your personal details to join the course.' },
  retTitle:     { ar: 'لدي بيانات مسجلة مسبقًا', en: 'I am already registered' },
  retSub:       { ar: 'أدخل رقم العميل ورقم الموبايل المسجل لمتابعة طلبك.', en: 'Enter your Client ID and registered mobile to go on.' },
  clientCode:   { ar: 'رقم العميل', en: 'Client ID' },
  clientHint:   { ar: 'الرقم اللي وصلك أول مرة سجّلت معانا.', en: 'The number you got when you first registered with us.' },
  back:         { ar: 'رجوع', en: 'Back' },

  /* step 2 */
  personal:     { ar: 'البيانات الشخصية', en: 'Personal details' },
  nameAr:       { ar: 'الاسم بالعربي', en: 'Name in Arabic' },
  nameEn:       { ar: 'الاسم بالإنجليزي', en: 'Name in English' },
  nameHint:     { ar: 'ثلاثي على الأقل (الاسم، الأب، الجد)', en: 'At least 3 names (first, father, grandfather)' },
  mobile:       { ar: 'رقم الموبايل', en: 'Mobile number' },
  mobileHint:   { ar: 'سنتواصل معك على هذا الرقم.', en: 'We will call you on this number.' },
  birth:        { ar: 'تاريخ الميلاد', en: 'Birth date' },
  gender:       { ar: 'النوع', en: 'Gender' },
  female:       { ar: 'أنثى', en: 'Female' },
  male:         { ar: 'ذكر', en: 'Male' },
  contact:      { ar: 'بيانات التواصل', en: 'Contact details' },
  email:        { ar: 'البريد الإلكتروني (اختياري)', en: 'E-mail (optional)' },
  address:      { ar: 'العنوان / المنطقة (اختياري)', en: 'Address / area (optional)' },
  childBox:     { ar: 'بيانات الطفل', en: 'Child details' },
  childFor:     { ar: 'التقديم لطفل', en: 'Applying for a child' },
  childForHint: { ar: 'لو التقديم لطفل، اكتب بياناته هنا.', en: 'If this is for a child, write their details here.' },
  questions:    { ar: 'أسئلة عن الدورة', en: 'About this course' },
  note:         { ar: 'نستخدم بياناتك فقط للتواصل معك بخصوص طلبك ودوراتنا.', en: 'We use your details only to contact you about your request and our courses.' },
  send:         { ar: 'إرسال الطلب', en: 'Send request' },
  sending:      { ar: 'بيتبعت…', en: 'Sending…' },
  yes:          { ar: 'نعم', en: 'Yes' },
  no:           { ar: 'لا', en: 'No' },

  /* after sending */
  doneTitle:    { ar: 'تم استلام طلبك', en: 'We received your request' },
  doneText:     { ar: 'هنكلّمك على رقم الموبايل اللي كتبته عشان نأكد المقعد.', en: 'We will call you on the mobile number you wrote to confirm the seat.' },
  yourCode:     { ar: 'رقم العميل بتاعك', en: 'Your Client ID' },
  yourCodeHint: { ar: 'احتفظ بالرقم ده، هتحتاجه في أي طلب جاي.', en: 'Keep this number: you will need it for any future request.' },
  copy:         { ar: 'نسخ', en: 'Copy' },
  copied:       { ar: 'اتنسخ', en: 'Copied' },
  knownClient:  { ar: 'الرقم ده مسجل معانا بالفعل، وهنكلّمك على نفس الرقم.', en: 'This number is already registered with us. We will call you on it.' },
  backToCourses:{ ar: 'رجوع للكورسات', en: 'Back to the courses' },
  applyNow:     { ar: 'قدّم الآن', en: 'Apply now' },
  applyFor:     { ar: 'التقديم على {group}', en: 'Applying for {group}' },
  noRound:      { ar: 'التقديم مقفول حاليًا على الدورة دي.', en: 'This course is not open for requests right now.' },

  /* the errors (ours, Arabic first) */
  e: {
    name_ar_required:      { ar: 'اكتب الاسم بالعربي.', en: 'Please write the name in Arabic.' },
    name_en_required:      { ar: 'اكتب الاسم بالإنجليزي.', en: 'Please write the name in English.' },
    name_ar_not_arabic:    { ar: 'الاسم بالعربي لازم يكون بحروف عربية.', en: 'The Arabic name must be in Arabic letters.' },
    name_en_not_english:   { ar: 'الاسم بالإنجليزي لازم يكون بحروف إنجليزية.', en: 'The English name must be in English letters.' },
    name_ar_three_parts:   { ar: 'الاسم بالعربي لازم يكون ثلاثي على الأقل (الاسم، الأب، الجد).', en: 'The Arabic name needs at least 3 names.' },
    name_en_three_parts:   { ar: 'الاسم بالإنجليزي لازم يكون ثلاثي على الأقل (الاسم، الأب، الجد).', en: 'The English name needs at least 3 names.' },
    child_name_ar_required:{ ar: 'اكتب اسم الطفل بالعربي.', en: 'Please write the child name in Arabic.' },
    child_name_en_required:{ ar: 'اكتب اسم الطفل بالإنجليزي.', en: 'Please write the child name in English.' },
    child_name_ar_not_arabic:  { ar: 'اسم الطفل بالعربي لازم يكون بحروف عربية.', en: 'The child Arabic name must be in Arabic letters.' },
    child_name_en_not_english: { ar: 'اسم الطفل بالإنجليزي لازم يكون بحروف إنجليزية.', en: 'The child English name must be in English letters.' },
    child_name_ar_three_parts: { ar: 'اسم الطفل بالعربي لازم يكون ثلاثي على الأقل.', en: 'The child Arabic name needs at least 3 names.' },
    child_name_en_three_parts: { ar: 'اسم الطفل بالإنجليزي لازم يكون ثلاثي على الأقل.', en: 'The child English name needs at least 3 names.' },
    child_details_required:{ ar: 'اكتب بيانات الطفل كاملة: الاسم بالعربي والإنجليزي، تاريخ الميلاد، والنوع.', en: 'Please write the child full details.' },
    mobile_invalid:        { ar: 'اكتب رقم موبايل مصري صح، مثال: 01012345678.', en: 'Please write a correct Egyptian mobile, e.g. 01012345678.' },
    birth_date_required:   { ar: 'اكتب تاريخ الميلاد.', en: 'Please write the birth date.' },
    birth_date_invalid:    { ar: 'تاريخ الميلاد ما ينفعش يكون في المستقبل.', en: 'The birth date cannot be in the future.' },
    gender_required:       { ar: 'اختار النوع.', en: 'Please choose the gender.' },
    email_invalid:         { ar: 'البريد الإلكتروني مش مكتوب صح.', en: 'The e-mail address is not valid.' },
    answer_required:       { ar: 'جاوب على: {q}', en: 'Please answer: {q}' },
    answer_invalid:        { ar: 'راجع إجابة: {q}', en: 'Please check your answer to: {q}' },
    answers_invalid:       { ar: 'حدّث الصفحة وجرّب تاني.', en: 'Please reload the page and try again.' },
    round_closed:          { ar: 'التقديم على الدورة دي اتقفل. اختار دورة تانية.', en: 'This course is not open for requests any more.' },
    round_full:            { ar: 'المجموعة دي اتملت. اختار مجموعة تانية.', en: 'This group is full. Please choose another one.' },
    round_ended:           { ar: 'المجموعة دي خلصت. اختار مجموعة تانية.', en: 'This group has ended. Please choose another one.' },
    client_not_found:      { ar: 'رقم العميل ورقم الموبايل مش متطابقين مع اللي عندنا.', en: 'The Client ID and the mobile number do not match our records.' },
    client_code_required:  { ar: 'اكتب رقم العميل.', en: 'Please write your Client ID.' },
    already_enrolled:      { ar: 'أنت مسجّل في المجموعة دي بالفعل.', en: 'You are already enrolled in this group.' },
    too_many:              { ar: 'أنت بعت أكتر من طلب. هنكلّمك قريب.', en: 'You already sent several requests. We will contact you soon.' },
    busy:                  { ar: 'الضغط عالي دلوقتي. جرّب بعد شوية.', en: 'We receive many requests right now. Please try again later.' },
    too_long:              { ar: 'في بيانات طويلة زيادة. اختصرها وجرّب تاني.', en: 'Some answers are too long.' },
    response_id_required:  { ar: 'حدّث الصفحة وجرّب تاني.', en: 'Please reload the page and try again.' },
    error:                 { ar: 'حصلت مشكلة عندنا. جرّب تاني بعد شوية.', en: 'Something went wrong on our side. Please try again.' },
  } as Record<string, Bi>,
};

export type ApplyErrorCode = keyof typeof AP.e;
