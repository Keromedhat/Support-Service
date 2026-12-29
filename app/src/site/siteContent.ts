/* The About / Opening / Content texts in the visitor's language (Arabic in aboutContent.ts, English in aboutContent_en.ts). */
import { useLang } from './core';
import { about, contentIntro, opening, segments } from './aboutContent';
import { aboutEn, contentIntroEn, openingEn, segmentsEn } from './aboutContent_en';

const all = {
  ar: { about, contentIntro, segments, opening },
  en: { about: aboutEn, contentIntro: contentIntroEn, segments: segmentsEn, opening: openingEn },
};

export function useContent() {
  return all[useLang().lang];
}
