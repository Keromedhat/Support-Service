import { useI18n } from '../../lib/i18n';

/** One answer of the online request form (the question text is copied when the client applies). */
export type FormAnswer = { question_id: number; question: string; type: string; answer: unknown };

/** An answer as plain text (also used in the Excel file). */
export function answerText(a: unknown, yes: string, no: string): string {
  if (a === true) return yes;
  if (a === false) return no;
  if (Array.isArray(a)) return a.join(', ');
  return a == null ? '' : String(a);
}

/** "Answers from the online form" in the enrollment panel. */
export function FormAnswers({ answers }: { answers: FormAnswer[] }) {
  const { t } = useI18n();
  if (answers.length === 0) return null;
  return (
    <>
      <h3 className="h3">{t('formAnswers')}</h3>
      <dl className="answers">
        {answers.map((a) => (
          <div key={a.question_id}>
            <dt>{a.question}</dt>
            <dd>{answerText(a.answer, t('yes'), t('no')) || '—'}</dd>
          </div>
        ))}
      </dl>
    </>
  );
}
