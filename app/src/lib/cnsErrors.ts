/**
 * The centre raises its refusals as codes (sometimes as an ALL_CAPS message). The screens show the
 * Arabic wording here instead of the raw code, and keep the code itself for support.
 */
const MAP: Record<string, { ar: string; en: string }> = {
  not_allowed: { ar: 'مش معاك صلاحية الجزء ده.', en: 'You do not have access to this part.' },
  manager_only: { ar: 'التعديل ده للمدير بس.', en: 'Only a manager can do this.' },
  proof_required: { ar: 'التحويل لازم معاه صورة إثبات التحويل.', en: 'A transfer needs the transfer screenshot.' },
  VOID_PAYMENTS_FIRST: { ar: 'لازم تلغي الدفعات المسجلة على الجلسة الأول، وبعدها صحّح الحضور.', en: 'Void the session payments first, then correct the attendance.' },
  OUTSIDE_AVAILABILITY: { ar: 'الوقت ده خارج مواعيد المشير.', en: 'That time is outside the counsellor hours.' },
  SLOT_TAKEN: { ar: 'الوقت ده محجوز بالفعل.', en: 'That slot is already taken.' },
  ROOM_UNAVAILABLE: { ar: 'مفيش غرفة فاضية في الوقت ده.', en: 'No room is free at that time.' },
  SESSION_ALREADY_STARTED: { ar: 'الجلسة بدأت، مش ينفع تتلغي.', en: 'The session has started, it cannot be cancelled.' },
  CANNOT_CANCEL_STATUS: { ar: 'حالة الجلسة دي مش ينفع تتلغي.', en: 'A session in this state cannot be cancelled.' },
  INVALID_STATUS_FOR_RESCHEDULE: { ar: 'حالة الجلسة دي مش ينفع تأجيلها.', en: 'A session in this state cannot be moved.' },
  BOOKING_NOT_FOUND: { ar: 'الجلسة مش موجودة.', en: 'Booking not found.' },
  BENEFICIARY_BANNED: { ar: 'المستفيد موقوف بسبب مخالفة، لازم انتهاء المدة أو إلغاء المخالفة.', en: 'The beneficiary is banned after a violation.' },
  MARRIED_ONLY: { ar: 'المشير ده بيقبل المتزوجين بس.', en: 'This counsellor only takes married beneficiaries.' },
  AGE_OUT_OF_RANGE: { ar: 'السن بره الفئة اللي المشير بيقبلها.', en: 'The age is outside the counsellor range.' },
  NOT_ACCEPTING_COUPLE: { ar: 'المشير ده مش بيقبل الجلسات الزوجية.', en: 'This counsellor does not take couple sessions.' },
  NOT_ACCEPTING_INDIVIDUAL: { ar: 'المشير ده مش بيقبل الجلسات الفردية.', en: 'This counsellor does not take individual sessions.' },
  VIOLATION_NOT_FOUND_OR_ALREADY_WAIVED: { ar: 'المخالفة مش موجودة أو تم إلغاؤها قبل كده.', en: 'The violation is missing or already waived.' },
  RECORD_NOT_FOUND: { ar: 'السجل مش موجود.', en: 'Record not found.' },
  HAS_HISTORY: { ar: 'عليه بيانات مرتبطة، مش ينفع يتحذف نهائي. استخدم الأرشفة.', en: 'It has history attached, so it cannot be deleted. Archive it instead.' },
  confirm_mismatch: { ar: 'الاسم اللي اتكتب مش مطابق لاسم السجل، مفيش حذف.', en: 'The typed name does not match this record, so nothing was deleted.' },
  ARCHIVE_PERMISSION_REQUIRED: { ar: 'مش معاك صلاحية الأرشفة.', en: 'You do not have the archive permission.' },
  INVALID_ARCHIVE_REQUEST: { ar: 'طلب أرشفة غير صحيح.', en: 'Invalid archive request.' },
  phone_used: { ar: 'الموبايل ده مسجل لمشير تاني.', en: 'Another counsellor already has this phone.' },
  phone_required: { ar: 'الموبايل مطلوب.', en: 'The phone is required.' },
  name_required: { ar: 'الاسم مطلوب.', en: 'The name is required.' },
  share_invalid: { ar: 'نسبة المشير لازم تكون من ٠ لـ ١٠٠.', en: 'The share must be between 0 and 100.' },
  role_invalid: { ar: 'الدور غير معروف.', en: 'Unknown role.' },
  system_account: { ar: 'حساب الأتمتة بيحتفظ بدوره.', en: 'The automation account keeps its role.' },
  not_found: { ar: 'مش موجود.', en: 'Not found.' },
  date_required: { ar: 'التاريخ مطلوب.', en: 'The date is required.' },
  amount_invalid: { ar: 'المبلغ غير صحيح.', en: 'The amount is not valid.' },
  already_cancelled: { ar: 'الجلسة ملغية بالفعل.', en: 'Already cancelled.' },
  OVERPAYMENT_NOT_ALLOWED: { ar: 'المبلغ أكبر من المطلوب على الجلسة.', en: 'The amount is more than the session owes.' },
  SETTLEMENT_EXCEEDS: { ar: 'التسوية أكبر من المستحق للمشير.', en: 'The settlement is more than the counsellor is owed.' },
  NO_PRICE: { ar: 'مفيش سعر متسجل للمشير في النوع ده.', en: 'The counsellor has no price for this session type.' },
  INVALID_AMOUNT: { ar: 'المبلغ لازم يكون أكبر من صفر.', en: 'The amount must be more than zero.' },
  INSUFFICIENT_FUNDS: { ar: 'الرصيد في الحساب مش كافي.', en: 'The account balance is not enough.' },
};

/** Translate a refusal: a known code, a known message, or the raw text as a last resort. */
export function cnsErrorText(code?: string | null, msg?: string | null, ar = true): string {
  const key = (code ?? '').trim();
  const m = MAP[key] ?? MAP[(msg ?? '').trim().split(/[\s:]/)[0]];
  if (m) return ar ? m.ar : m.en;
  const text = (msg ?? '').trim();
  if (!text) return ar ? 'حصل خطأ غير متوقع.' : 'Something went wrong.';
  if (/^[A-Z0-9_]+$/.test(text)) {
    return ar ? `المركز رفض العملية (${text}).` : `The centre refused it (${text}).`;
  }
  return text;
}
