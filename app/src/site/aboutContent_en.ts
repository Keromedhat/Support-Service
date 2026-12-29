/* The English version of aboutContent.ts (same shape, same order). Edit the words here for English mode. */
import type { Segment } from './aboutContent';

export const aboutEn = {
  vision: { title: 'Our vision', text: 'A complete person in Christ Jesus.' },
  who: {
    title: 'Who we are',
    text: 'A non-profit church service of the Coptic Orthodox Church, focused on integrated mental health. We help build awareness and offer psychological and spiritual support to all groups and ages, and we give technical advice to bodies that want to start similar services.',
  },
  mission: {
    title: 'Our mission',
    text: 'We walk with people on their journey towards awareness, recovery and growth. We offer psychological and spiritual support designed for the needs of every age, believing that every person has a real chance of healing, change and hope.',
  },
  tagline: 'Coptic Orthodox Church · Since 2018',
  serveTitle: 'We walk with people through every stage of life',
  serveIntro: 'From childhood to maturity, with programmes that respect age, psychological and spiritual differences.',
};

export const contentIntroEn = {
  title: 'What we have offered over the last seven years',
  years: '2018 – 2025',
  lead: 'Specialised programmes that join spiritual depth with scientific accuracy, for every age.',
  text: 'Since it started in June 2018, the Support Service has answered the real needs of the church and society by designing and running specialised programmes that join spiritual depth with scientific accuracy. They reach every group, from children to servants, and their impact covers awareness, prevention, psychological support, empowerment and specialised training.',
};

export const segmentsEn: Segment[] = [
  {
    id: 'children',
    short: 'Safe and confident, knows their feelings and protects themselves.',
    name: 'Children',
    brief: 'We help the child become safe and confident, aware of their body and feelings, able to protect themselves, and ready for healthy relationships for life.',
    intro: 'Preventive and educational programmes that support healthy psychological growth, build self-confidence, and form safe relationships with oneself and others.',
    programs: [
      {
        name: 'Interactive workshops for children',
        short: 'Workshops on feelings, protection and healthy boundaries.',
        brief: 'Interactive workshops that help the child understand their feelings, protect themselves and build safe relationships.',
        points: [
          'Recognising and expressing feelings',
          'Managing anger and emotions',
          'Protection from abuse (emotional, physical and sexual)',
          'Safe, age-appropriate sex education',
          'Dealing with bullying and verbal or physical aggression',
          'Building healthy personal boundaries',
        ],
      },
    ],
    impact: 'These workshops gave children an early awareness of their rights and psychological needs, and built a safe environment in the embrace of the church.',
  },
  {
    id: 'teens',
    short: 'Understands themselves and builds relationships with clear boundaries.',
    name: 'Teenagers',
    brief: 'We walk with teenagers as they understand themselves, tell their thoughts from their feelings, and build relationships with clear boundaries, to live with inner confidence and self-discipline.',
    intro: 'Three specialised summer courses every year, designed for teenagers who are building their psychological and sexual identity, with new topics each year.',
    programs: [
      {
        name: 'Level Up 1',
        short: 'Self-discovery, acceptance, and managing fear and anger.',
        brief: 'A fast track to discover deep needs, taste unconditional acceptance, and tell self-worth from the pressure to please people. Teens learn to manage fear and anger and let go of guilt, leaving with a firm identity and the confidence for balanced success inside and out.',
      },
      {
        name: 'Level Up 2',
        short: 'Untangling thoughts, healthy relationships, and setting boundaries.',
        brief: 'A deeper journey: from untangling thoughts and feelings and spotting thinking errors, to a healthy view of relationships, setting boundaries and protecting rights and freedom, with an open space to talk about love and safe sex education.',
      },
      {
        name: 'Be Wise',
        short: 'Dreams and goals, the digital world, and choosing friends.',
        brief: 'A journey of awareness that helps teens see how unique and valuable they are and turn dreams into clear goals, with honest talks about media, the virtual world, social media and online pornography, choosing friends and setting boundaries.',
      },
    ],
    impact: 'These programmes used many tools — talks, group activities, art, and safe spaces to share — so teenagers could go through deep personal growth.',
  },
  {
    id: 'youth',
    short: 'Discovers themselves and builds life on love and faith.',
    name: 'Youth',
    brief: 'We help young people discover themselves, make peace with their past, and build their lives on love and faith, to become mature witnesses of the truth.',
    intro: 'Step-by-step programmes to build a person who is spiritually and psychologically mature, from the TRUST school of personal growth to specialised workshops.',
    programs: [
      {
        name: 'TRUST School',
        short: 'A personal growth journey that ends in peace with oneself, others and God.',
        tag: 'Personal growth',
        brief: 'A step-by-step programme, each course three months long: it starts with a healthy self-image, then emotional intelligence, uncovering core thoughts and beliefs, meeting needs in healthy ways, facing the wounds of abuse and setting clear boundaries, and ends with three reconciliations: with oneself, with others, and with God.',
        points: [
          'Training meetings and psychological and spiritual talks',
          'Organised sharing groups',
          'Reading selected books',
          'Personal homework and life practice',
        ],
      },
      {
        name: 'Sacred Search',
        short: 'A mature view of relationships before marriage.',
        tag: 'For engaged couples and those preparing for marriage',
        brief: 'Exploring the reasons for marriage and building a mature view of relationships by reading Gary Thomas\'s book "The Sacred Search", through discussions, practical exercises and shared prayer, so participants make a wise, responsible decision in line with the Orthodox faith.',
      },
      {
        name: 'To Witness to the Truth',
        short: 'Christian answers to today\'s questions of faith.',
        tag: 'Christian thinking',
        brief: 'An apologetic and spiritual journey through today\'s big questions: from the Old Testament to the mystery of the Trinity, free will, suffering and evil, the resurrection, and why the Bible could not have been changed — so participants become real witnesses of the truth.',
      },
      {
        name: 'Inner Healing',
        short: 'Healing past wounds and experiencing forgiveness.',
        tag: 'For youth and servants',
        brief: 'A deep path to discover God\'s healing heart: seeing how the past affects the present, untangling thoughts and beliefs, facing struggles, setting boundaries that protect the soul, and experiencing the healing of confession and forgiveness.',
      },
    ],
    impact: 'These activities brought real change to young people and servants, towards more maturity and psychological and spiritual wholeness.',
  },
  {
    id: 'families',
    short: 'Mature family roles that balance love and responsibility.',
    name: 'Families',
    brief: 'We help people live their family roles with maturity, through a faith-based view and life skills that balance love and responsibility.',
    intro: 'The Service gives special care to supporting, building and growing families.',
    programs: [
      {
        name: 'A Man After His Heart',
        short: 'Monthly meetings for men on manhood, marriage and fatherhood.',
        tag: 'Meetings for men',
        brief: 'A full path to help men grow spiritually and psychologically: monthly meetings with prayer, reflection and honest talks about Christian manhood and the roles of a loving husband and responsible father, plus retreats, spiritual days, and sports and social activities.',
      },
      {
        name: 'Unfading Beauty',
        short: 'A healthy, strong start for newly married couples.',
        tag: 'For newly married couples',
        brief: 'A spiritual and practical journey for new couples: discovering God\'s dream for life and marriage, a healthy relationship with the families, communication, shared responsibilities and money, honest talk about intimacy, healing past wounds and tools to solve conflicts.',
      },
      {
        name: 'Positive Parenting',
        short: 'Parenting skills from birth to the teenage years.',
        tag: 'Meetings for parents',
        brief: 'A practical path for parents to understand the child\'s psychological and behavioural needs from birth to adolescence: a healthy view of parenting, loving communication, clear boundaries without violence, and real-life tools for emotions and daily routines.',
      },
    ],
    impact: 'These meetings strengthened families in the church and helped parents walk with their children with wisdom and awareness.',
  },
  {
    id: 'servants',
    short: 'Servants trained to understand and walk with the new generation.',
    name: 'Servants',
    brief: 'We train servants who understand the psychology of each age, communicate well with the new generation, and apply psychological prevention to today\'s issues.',
    intro: 'Servants are the backbone of church work, so the Support Service trains them psychologically and intellectually.',
    programs: [
      {
        name: 'Focused training',
        short: 'Understanding the psychological needs of every age.',
        brief: 'Practical training that helps servants understand and walk with the people they serve.',
        points: [
          'Psychological needs at every age',
          'What teenagers are like and how to walk with them',
          'The psychology of today\'s generation (Gen Alpha and after)',
        ],
      },
      {
        name: 'Specialised diploma',
        short: 'Addiction and sexual identity from a Christian view.',
        brief: 'A specialised diploma on addiction and sexual identity.',
        points: [
          'Addictive behaviours (types, causes and prevention)',
          'Helping with addiction (including pornography, video games and compulsive relationships)',
          'Building a healthy sexual identity from a Christian view',
        ],
      },
    ],
    impact: 'These programmes gave servants scientific and practical tools to offer first-level psychological care and to work together with the specialist team in the church.',
  },
];

export const openingEn = {
  badge: 'Our new centre',
  title: 'Opening of the Support Service centre',
  place: 'St. George the Great Martyr Church, Manshiyat El-Tahrir',
  text: 'The Service began a new stage by opening its centre, with the priests, servants and friends of the Service, as a safe place for support, care and growth.',
  photos: [
    { src: '/opening/1.jpg', caption: 'Cutting the opening ribbon' },
    { src: '/opening/6.jpg', caption: 'The opening talk' },
    { src: '/opening/2.jpg', caption: 'The Service family with the priests' },
    { src: '/opening/4.jpg', caption: 'The priests on the opening day' },
    { src: '/opening/7.jpg', caption: 'The opening meeting in the Service hall' },
    { src: '/opening/5.jpg', caption: 'The Support Service family', wide: true },
    { src: '/opening/3.jpg', caption: 'A group photo with the priests and guests' },
    { src: '/opening/8.jpg', caption: 'The joy of the opening' },
  ] as { src: string; caption: string; wide?: boolean }[],
};
