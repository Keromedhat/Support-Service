/* =====================================================================================
   The OLD public site's own texts, copied out of its bundle exactly as they are (no rewriting).
   Arabic and English both, because the old site has both and the language switch must keep working.
   Read from the live old site (support-service-home.pages.dev) on 2026-12-28 by walking its five
   stage tabs in both languages. Source of truth for anything in sections.tsx.
   ===================================================================================== */
export type Bi = { ar: string; en: string };
export type OldProgram = { title: Bi; short: Bi; details: Bi; points: Bi[] };
export type OldStage = { pill: Bi; name: Bi; intro: Bi; programs: OldProgram[]; impact: Bi; prev: Bi | null; next: Bi | null };

export const OLD = {
 "hero": {
  "title": {
   "ar": "خدمة المساندة",
   "en": "Support Service"
  },
  "slogan": {
   "ar": "ليكن نور",
   "en": "Let there be light"
  },
  "sub": {
   "ar": "الكنيسة القبطية الأرثوذكسية · منذ 2018",
   "en": "Coptic Orthodox Church · Since 2018"
  },
  "ctaAbout": {
   "ar": "تعرّف علينا",
   "en": "Get to know us"
  },
  "ctaCourses": {
   "ar": "تصفّح الكورسات",
   "en": "Browse courses"
  }
 },
 "cards": [
  {
   "title": {
    "ar": "الرؤية",
    "en": "Our vision"
   },
   "text": {
    "ar": "إنسانًا كاملًا في المسيح يسوع.",
    "en": "A complete person in Christ Jesus."
   }
  },
  {
   "title": {
    "ar": "من نحن",
    "en": "Who we are"
   },
   "text": {
    "ar": "خدمة كنسية لا تهدف إلى الربح، تتبع الكنيسة القبطية الأرثوذكسية، وتركّز على الصحة النفسية المتكاملة. نساهم في بناء الوعي، وتقديم الدعم النفسي والروحي لمختلف الفئات والأعمار، كما نقدّم استشارات فنية للكيانات الساعية إلى إطلاق خدمات مشابهة.",
    "en": "A non-profit church service of the Coptic Orthodox Church, focused on integrated mental health. We help build awareness and offer psychological and spiritual support to all groups and ages, and we give technical advice to bodies that want to start similar services."
   }
  },
  {
   "title": {
    "ar": "الرسالة",
    "en": "Our mission"
   },
   "text": {
    "ar": "نرافق الإنسان في رحلته نحو الوعي، التعافي، والنمو؛ فنقدّم دعمًا نفسيًا وروحيًا مصمّمًا ليلبّي احتياجاته في كل مرحلة عمرية، مؤمنين أن لكل شخص فرصة أصيلة للشفاء والتغيير والرجاء.",
    "en": "We walk with people on their journey towards awareness, recovery and growth. We offer psychological and spiritual support designed for the needs of every age, believing that every person has a real chance of healing, change and hope."
   }
  }
 ],
 "serve": {
  "title": {
   "ar": "نرافق الإنسان في كل مراحل حياته",
   "en": "We walk with people through every stage of life"
  },
  "intro": {
   "ar": "من الطفولة حتى النضج، ببرامج تراعي الفروق العمرية والنفسية والروحية.",
   "en": "From childhood to maturity, with programmes that respect age, psychological and spiritual differences."
  }
 },
 "strip": [
  {
   "n": "1",
   "name": {
    "ar": "الأطفال",
    "en": "Children"
   },
   "short": {
    "ar": "آمن وواثق، يعرف مشاعره ويحمي نفسه.",
    "en": "Safe and confident, knows their feelings and protects themselves."
   }
  },
  {
   "n": "2",
   "name": {
    "ar": "المراهقون",
    "en": "Teenagers"
   },
   "short": {
    "ar": "يفهم ذاته ويبني علاقات بحدود واضحة.",
    "en": "Understands themselves and builds relationships with clear boundaries."
   }
  },
  {
   "n": "3",
   "name": {
    "ar": "الشباب",
    "en": "Youth"
   },
   "short": {
    "ar": "يكتشف ذاته ويؤسس حياته على المحبة والإيمان.",
    "en": "Discovers themselves and builds life on love and faith."
   }
  },
  {
   "n": "4",
   "name": {
    "ar": "الأسر",
    "en": "Families"
   },
   "short": {
    "ar": "أدوار أسرية ناضجة بين المحبة والمسؤولية.",
    "en": "Mature family roles that balance love and responsibility."
   }
  },
  {
   "n": "5",
   "name": {
    "ar": "الخدام",
    "en": "Servants"
   },
   "short": {
    "ar": "خدام مؤهلون لفهم الجيل ومرافقته.",
    "en": "Servants trained to understand and walk with the new generation."
   }
  }
 ],
 "opening": {
  "badge": {
   "ar": "افتتاح المقر",
   "en": "Our new centre"
  },
  "title": {
   "ar": "افتتاح مقر خدمة المساندة",
   "en": "Opening of the Support Service centre"
  },
  "place": {
   "ar": "كنيسة الشهيد العظيم مارجرجس بمنشية التحرير",
   "en": "St. George the Great Martyr Church, Manshiyat El-Tahrir"
  },
  "text": {
   "ar": "بدأت الخدمة مرحلة جديدة بافتتاح مقرها، بحضور الآباء الكهنة وخدام وأصدقاء الخدمة، ليكون مكانًا آمنًا للمرافقة والدعم والنمو.",
   "en": "The Service began a new stage by opening its centre, with the priests, servants and friends of the Service, as a safe place for support, care and growth."
  },
  "items": [
   {
    "src": "/opening/1.jpg",
    "main": true,
    "wide": false,
    "cap": {
     "ar": "قص شريط افتتاح المقر",
     "en": "Cutting the opening ribbon"
    }
   },
   {
    "src": "/opening/6.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "كلمة الافتتاح",
     "en": "The opening talk"
    }
   },
   {
    "src": "/opening/2.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "أسرة الخدمة مع الآباء الكهنة",
     "en": "The Service family with the priests"
    }
   },
   {
    "src": "/opening/4.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "الآباء الكهنة في يوم الافتتاح",
     "en": "The priests on the opening day"
    }
   },
   {
    "src": "/opening/7.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "لقاء الافتتاح في قاعة الخدمة",
     "en": "The opening meeting in the Service hall"
    }
   },
   {
    "src": "/opening/5.jpg",
    "main": false,
    "wide": true,
    "cap": {
     "ar": "أسرة خدمة المساندة",
     "en": "The Support Service family"
    }
   },
   {
    "src": "/opening/3.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "صورة تذكارية مع الآباء والضيوف",
     "en": "A group photo with the priests and guests"
    }
   },
   {
    "src": "/opening/8.jpg",
    "main": false,
    "wide": false,
    "cap": {
     "ar": "فرحة الافتتاح",
     "en": "The joy of the opening"
    }
   }
  ]
 },
 "content": {
  "badge": {
   "ar": "محتوانا",
   "en": "Our content"
  },
  "title": {
   "ar": "ما قدّمناه خلال السنوات السبع الماضية",
   "en": "What we have offered over the last seven years"
  },
  "years": {
   "ar": "2018 – 2025",
   "en": "2018 – 2025"
  },
  "lead": {
   "ar": "برامج متخصصة تجمع بين العمق الروحي والدقة العلمية، لكل مرحلة عمرية.",
   "en": "Specialised programmes that join spiritual depth with scientific accuracy, for every age."
  }
 },
 "stages": [
  {
   "pill": {
    "ar": "المرحلة 1 من 5",
    "en": "Stage 1 of 5"
   },
   "name": {
    "ar": "الأطفال",
    "en": "Children"
   },
   "intro": {
    "ar": "استهدفت الخدمة شريحة الأطفال ببرامج وقائية وتربوية تهدف إلى دعم النمو النفسي السليم، وتعزيز الثقة بالنفس، وتشكيل علاقات آمنة مع الذات والآخرين.",
    "en": "Preventive and educational programmes that support healthy psychological growth, build self-confidence, and form safe relationships with oneself and others."
   },
   "programs": [
    {
     "title": {
      "ar": "ورش عمل تفاعلية للأطفال",
      "en": "Interactive workshops for children"
     },
     "short": {
      "ar": "ورش عن المشاعر والحماية والحدود الصحية.",
      "en": "Workshops on feelings, protection and healthy boundaries."
     },
     "details": {
      "ar": "ورش تفاعلية تساعد الطفل على فهم مشاعره وحماية نفسه وبناء علاقات آمنة.",
      "en": "Interactive workshops that help the child understand their feelings, protect themselves and build safe relationships."
     },
     "points": [
      {
       "ar": "التعبير عن المشاعر والتعرف عليها",
       "en": "Recognising and expressing feelings"
      },
      {
       "ar": "مهارات إدارة الغضب والانفعالات",
       "en": "Managing anger and emotions"
      },
      {
       "ar": "الحماية من الإيذاء (النفسي، الجسدي، والجنسي)",
       "en": "Protection from abuse (emotional, physical and sexual)"
      },
      {
       "ar": "التربية الجنسية الآمنة الملائمة للمرحلة العمرية",
       "en": "Safe, age-appropriate sex education"
      },
      {
       "ar": "التعامل مع التنمر والعدوان اللفظي والجسدي",
       "en": "Dealing with bullying and verbal or physical aggression"
      },
      {
       "ar": "تكوين الحدود الشخصية الصحية",
       "en": "Building healthy personal boundaries"
      }
     ]
    }
   ],
   "impact": {
    "ar": "ساهمت هذه الورش في إحداث وعي مبكر لدى الأطفال بحقوقهم واحتياجاتهم النفسية، وبناء بيئة آمنة في حضن الكنيسة.",
    "en": "These workshops gave children an early awareness of their rights and psychological needs, and built a safe environment in the embrace of the church."
   },
   "prev": null,
   "next": {
    "ar": "المرحلة التالية: المراهقون ←",
    "en": "Next stage: Teenagers →"
   }
  },
  {
   "pill": {
    "ar": "المرحلة 2 من 5",
    "en": "Stage 2 of 5"
   },
   "name": {
    "ar": "المراهقون",
    "en": "Teenagers"
   },
   "intro": {
    "ar": "نُفّذت ثلاث دورات متخصصة سنويًا خلال فترة الصيف، صُمّمت بعناية لتناسب احتياجات المراهقين في مرحلة بناء الهوية النفسية والجنسية، بمحاور متجددة كل عام.",
    "en": "Three specialised summer courses every year, designed for teenagers who are building their psychological and sexual identity, with new topics each year."
   },
   "programs": [
    {
     "title": {
      "ar": "Level Up 1",
      "en": "Level Up 1"
     },
     "short": {
      "ar": "اكتشاف الذات والقبول وإدارة الخوف والغضب.",
      "en": "Self-discovery, acceptance, and managing fear and anger."
     },
     "details": {
      "ar": "مسار سريع لاكتشاف الاحتياجات العميقة وتذوّق القبول غير المشروط، والتمييز بين تقدير الذات وضغط رضا الناس، وتعلّم إدارة الخوف والغضب وتفكيك الإحساس بالذنب، ليخرج المراهق بهوية راسخة وثقة تقوده نحو نجاح متوازن من الداخل والخارج.",
      "en": "A fast track to discover deep needs, taste unconditional acceptance, and tell self-worth from the pressure to please people. Teens learn to manage fear and anger and let go of guilt, leaving with a firm identity and the confidence for balanced success inside and out."
     },
     "points": []
    },
    {
     "title": {
      "ar": "Level Up 2",
      "en": "Level Up 2"
     },
     "short": {
      "ar": "تفكيك الأفكار، والعلاقات الصحية، ووضع الحدود.",
      "en": "Untangling thoughts, healthy relationships, and setting boundaries."
     },
     "details": {
      "ar": "رحلة أعمق: من تفكيك الأفكار والمشاعر وكشف أخطاء التفكير، إلى بناء مفهوم صحي للعلاقات وتعلّم وضع الحدود وصون الحقوق والحرية، مع مساحة حوارية عن الحب والتربية الجنسية الآمنة، ليعيش المراهق علاقات ناضجة ومتوازنة بثقة ومسؤولية.",
      "en": "A deeper journey: from untangling thoughts and feelings and spotting thinking errors, to a healthy view of relationships, setting boundaries and protecting rights and freedom, with an open space to talk about love and safe sex education."
     },
     "points": []
    },
    {
     "title": {
      "ar": "Be Wise",
      "en": "Be Wise"
     },
     "short": {
      "ar": "الأحلام والأهداف، والعالم الرقمي، واختيار الأصدقاء.",
      "en": "Dreams and goals, the digital world, and choosing friends."
     },
     "details": {
      "ar": "رحلة وعي تساعد المراهق على إدراك تفرّده وقيمته وتحويل أحلامه إلى أهداف مدروسة، ونقاش جريء حول تأثير الإعلام والعالم الافتراضي ومواقع التواصل والإباحية الرقمية، واختيار الأصدقاء ورسم الحدود، لتطوير حكمة عملية تحمي الشباب.",
      "en": "A journey of awareness that helps teens see how unique and valuable they are and turn dreams into clear goals, with honest talks about media, the virtual world, social media and online pornography, choosing friends and setting boundaries."
     },
     "points": []
    }
   ],
   "impact": {
    "ar": "امتازت هذه البرامج بتنوع أدواتها بين المحاضرة، التفاعل الجماعي، التعبير الفني، والمساحات الآمنة للبوح والمشاركة، مما أتاح للمراهقين المرور بتجارب نمو شخصية عميقة.",
    "en": "These programmes used many tools — talks, group activities, art, and safe spaces to share — so teenagers could go through deep personal growth."
   },
   "prev": {
    "ar": "→ الأطفال",
    "en": "← Children"
   },
   "next": {
    "ar": "المرحلة التالية: الشباب ←",
    "en": "Next stage: Youth →"
   }
  },
  {
   "pill": {
    "ar": "المرحلة 3 من 5",
    "en": "Stage 3 of 5"
   },
   "name": {
    "ar": "الشباب",
    "en": "Youth"
   },
   "intro": {
    "ar": "برامج متدرّجة لبناء إنسان ناضج روحيًا ونفسيًا، من مدرسة TRUST لنمو الشخصية إلى ورش عمل متخصصة.",
    "en": "Step-by-step programmes to build a person who is spiritually and psychologically mature, from the TRUST school of personal growth to specialised workshops."
   },
   "programs": [
    {
     "title": {
      "ar": "مدرسة TRUST",
      "en": "TRUST School"
     },
     "short": {
      "ar": "رحلة لنمو الشخصية تنتهي بالمصالحة مع النفس والآخر والله.",
      "en": "A personal growth journey that ends in peace with oneself, others and God."
     },
     "details": {
      "ar": "برنامج متدرّج مدة كل دورة منه ثلاثة أشهر: يبدأ من تصحيح الصورة الذاتية، ثم الذكاء الوجداني، وكشف الأفكار والمعتقدات المحورية، وتلبية الاحتياجات بأساليب صحية، ومواجهة جروح الإساءات ورسم حدود واضحة في العلاقات، ويكتمل بثلاث مصالحات: مع النفس، ومع الآخر، ومع الله.",
      "en": "A step-by-step programme, each course three months long: it starts with a healthy self-image, then emotional intelligence, uncovering core thoughts and beliefs, meeting needs in healthy ways, facing the wounds of abuse and setting clear boundaries, and ends with three reconciliations: with oneself, with others, and with God."
     },
     "points": [
      {
       "ar": "لقاءات تدريبية ومحاضرات نفسية وروحية",
       "en": "Training meetings and psychological and spiritual talks"
      },
      {
       "ar": "مجموعات مشاركة منظمة للتفاعل والتكامل بين المشاركين",
       "en": "Organised sharing groups"
      },
      {
       "ar": "قراءة كتب مختارة تعزز العمق المعرفي",
       "en": "Reading selected books"
      },
      {
       "ar": "واجبات وتطبيقات حياتية شخصية للنمو العملي",
       "en": "Personal homework and life practice"
      }
     ]
    },
    {
     "title": {
      "ar": "البحث المقدس",
      "en": "Sacred Search"
     },
     "short": {
      "ar": "رؤية ناضجة للارتباط قبل الزواج.",
      "en": "A mature view of relationships before marriage."
     },
     "details": {
      "ar": "استكشاف دوافع الارتباط وبناء رؤية ناضجة للعلاقات، من خلال قراءة كتاب «البحث المقدس» لجاري توماس، في لقاءات حوارية وتمارين تطبيقية وصلاة مشتركة، ليتخذ المشاركون قرارًا واعيًا ومسؤولًا متسقًا مع الإيمان الأرثوذكسي.",
      "en": "Exploring the reasons for marriage and building a mature view of relationships by reading Gary Thomas's book \"The Sacred Search\", through discussions, practical exercises and shared prayer, so participants make a wise, responsible decision in line with the Orthodox faith."
     },
     "points": []
    },
    {
     "title": {
      "ar": "لأشهد للحق",
      "en": "To Witness to the Truth"
     },
     "short": {
      "ar": "إجابات مسيحية عن أسئلة الإيمان المعاصرة.",
      "en": "Christian answers to today's questions of faith."
     },
     "details": {
      "ar": "رحلة دفاعية-روحية في مواجهة الأسئلة الوجودية والفكرية المعاصرة: من العهد القديم إلى سر الثالوث، وأسئلة الإرادة الحرة والألم والشر والقيامة، ودلائل استحالة تحريف الكتاب المقدس، ليصير المشاركون شهودًا أصيلين للحق.",
      "en": "An apologetic and spiritual journey through today's big questions: from the Old Testament to the mystery of the Trinity, free will, suffering and evil, the resurrection, and why the Bible could not have been changed — so participants become real witnesses of the truth."
     },
     "points": []
    },
    {
     "title": {
      "ar": "الشفاء الداخلي",
      "en": "Inner Healing"
     },
     "short": {
      "ar": "شفاء جروح الماضي واختبار الغفران.",
      "en": "Healing past wounds and experiencing forgiveness."
     },
     "details": {
      "ar": "مسار عميق لاكتشاف قلب الله الشافي: فهم تأثير الماضي على الحاضر، وتفكيك الأفكار والمعتقدات، وضبط \"الزيج الإلهي\"، ومواجهة الصراعات ورسم حدود تحمي النفس، واختبار شفاء الاعتراف والغفران.",
      "en": "A deep path to discover God's healing heart: seeing how the past affects the present, untangling thoughts and beliefs, facing struggles, setting boundaries that protect the soul, and experiencing the healing of confession and forgiveness."
     },
     "points": []
    }
   ],
   "impact": {
    "ar": "ساهمت هذه الأنشطة في إحداث تحوّل حقيقي لدى الشباب والخدام نحو مزيد من النضج والتكامل النفسي والروحي.",
    "en": "These activities brought real change to young people and servants, towards more maturity and psychological and spiritual wholeness."
   },
   "prev": {
    "ar": "→ المراهقون",
    "en": "← Teenagers"
   },
   "next": {
    "ar": "المرحلة التالية: الأسر ←",
    "en": "Next stage: Families →"
   }
  },
  {
   "pill": {
    "ar": "المرحلة 4 من 5",
    "en": "Stage 4 of 5"
   },
   "name": {
    "ar": "الأسر",
    "en": "Families"
   },
   "intro": {
    "ar": "أولت الخدمة اهتمامًا خاصًا بدعم الأسر وتكوينها وتطويرها.",
    "en": "The Service gives special care to supporting, building and growing families."
   },
   "programs": [
    {
     "title": {
      "ar": "رجل حسب قلبه",
      "en": "A Man After His Heart"
     },
     "short": {
      "ar": "لقاءات شهرية للرجال عن الرجولة ودور الزوج والأب.",
      "en": "Monthly meetings for men on manhood, marriage and fatherhood."
     },
     "details": {
      "ar": "مسار متكامل لدعم الرجال نحو النضج الروحي والنفسي: لقاءات شهرية تجمع بين الصلاة والتأمل والنقاش الصريح حول الرجولة المسيحية وأدوار الرجل كزوج محب وأب مسؤول، مع مؤتمرات خارجية وأيام روحية مركّزة وأنشطة رياضية واجتماعية تعزّز الصداقة والدعم المتبادل.",
      "en": "A full path to help men grow spiritually and psychologically: monthly meetings with prayer, reflection and honest talks about Christian manhood and the roles of a loving husband and responsible father, plus retreats, spiritual days, and sports and social activities."
     },
     "points": []
    },
    {
     "title": {
      "ar": "جمال لا يذبل",
      "en": "Unfading Beauty"
     },
     "short": {
      "ar": "بداية صحية وقوية للأزواج الجدد.",
      "en": "A healthy, strong start for newly married couples."
     },
     "details": {
      "ar": "رحلة روحية-عملية للأزواج الجدد: اكتشاف حلم الله للحياة والزواج، وبناء علاقة صحية مع الأهل، وفن التواصل ومسؤوليات الزوجين والمال، والحديث بصراحة عن العلاقة الحميمية، ومداواة جراح الماضي وإتقان أدوات حل النزاعات.",
      "en": "A spiritual and practical journey for new couples: discovering God's dream for life and marriage, a healthy relationship with the families, communication, shared responsibilities and money, honest talk about intimacy, healing past wounds and tools to solve conflicts."
     },
     "points": []
    },
    {
     "title": {
      "ar": "التربية الإيجابية",
      "en": "Positive Parenting"
     },
     "short": {
      "ar": "مهارات التربية من الميلاد حتى المراهقة.",
      "en": "Parenting skills from birth to the teenage years."
     },
     "details": {
      "ar": "مسار عملي متكامل للوالدين لفهم احتياجات الطفل النفسية والسلوكية منذ الميلاد حتى المراهقة: تصحيح الصورة الذهنية عن التربية، ومهارات التواصل المحب، ووضع حدود واضحة دون عنف، وتطبيقات واقعية لإدارة الانفعالات والروتين اليومي.",
      "en": "A practical path for parents to understand the child's psychological and behavioural needs from birth to adolescence: a healthy view of parenting, loving communication, clear boundaries without violence, and real-life tools for emotions and daily routines."
     },
     "points": []
    }
   ],
   "impact": {
    "ar": "ساهمت هذه اللقاءات في تقوية البنية الأسرية داخل الكنيسة، وتمكين الأهل من مرافقة أبنائهم بحكمة ووعي.",
    "en": "These meetings strengthened families in the church and helped parents walk with their children with wisdom and awareness."
   },
   "prev": {
    "ar": "→ الشباب",
    "en": "← Youth"
   },
   "next": {
    "ar": "المرحلة التالية: الخدام ←",
    "en": "Next stage: Servants →"
   }
  },
  {
   "pill": {
    "ar": "المرحلة 5 من 5",
    "en": "Stage 5 of 5"
   },
   "name": {
    "ar": "الخدام",
    "en": "Servants"
   },
   "intro": {
    "ar": "تمثل هذه الفئة العمود الفقري للعمل الكنسي، ولهذا حرصت \"خدمة المساندة\" على تأهيلهم نفسيًا وفكريًا.",
    "en": "Servants are the backbone of church work, so the Support Service trains them psychologically and intellectually."
   },
   "programs": [
    {
     "title": {
      "ar": "تدريبات مركّزة",
      "en": "Focused training"
     },
     "short": {
      "ar": "فهم الاحتياجات النفسية لكل مرحلة عمرية.",
      "en": "Understanding the psychological needs of every age."
     },
     "details": {
      "ar": "تدريبات عملية تساعد الخادم على فهم من يخدمهم ومرافقتهم.",
      "en": "Practical training that helps servants understand and walk with the people they serve."
     },
     "points": [
      {
       "ar": "الاحتياجات النفسية في كل مرحلة عمرية",
       "en": "Psychological needs at every age"
      },
      {
       "ar": "خصائص المراهقين وكيفية مرافقتهم",
       "en": "What teenagers are like and how to walk with them"
      },
      {
       "ar": "فهم سيكولوجية الجيل المعاصر (جيل ألفا وما بعده)",
       "en": "The psychology of today's generation (Gen Alpha and after)"
      }
     ]
    },
    {
     "title": {
      "ar": "دبلومة تخصصية متكاملة",
      "en": "Specialised diploma"
     },
     "short": {
      "ar": "الإدمان والهوية الجنسية من منظور مسيحي.",
      "en": "Addiction and sexual identity from a Christian view."
     },
     "details": {
      "ar": "دبلومة متخصصة في الإدمان والهوية الجنسية.",
      "en": "A specialised diploma on addiction and sexual identity."
     },
     "points": [
      {
       "ar": "السلوكيات الإدمانية (أنماطها، أسبابها، والوقاية منها)",
       "en": "Addictive behaviours (types, causes and prevention)"
      },
      {
       "ar": "التدخلات الفعالة في التعامل مع الإدمان (بما يشمل الإباحية، الألعاب الإلكترونية، العلاقات القهرية)",
       "en": "Helping with addiction (including pornography, video games and compulsive relationships)"
      },
      {
       "ar": "بناء الهوية الجنسية الصحية من منظور مسيحي",
       "en": "Building a healthy sexual identity from a Christian view"
      }
     ]
    }
   ],
   "impact": {
    "ar": "أتاحت هذه البرامج للخدام امتلاك أدوات علمية وعملية تمكّنهم من تقديم رعاية نفسية أولية، والعمل بتكامل مع الفريق المختص داخل الكنيسة.",
    "en": "These programmes gave servants scientific and practical tools to offer first-level psychological care and to work together with the specialist team in the church."
   },
   "prev": {
    "ar": "→ الأسر",
    "en": "← Families"
   },
   "next": {
    "ar": "التالي: الكورسات المتاحة للتسجيل ←",
    "en": "Next: courses open for requests →"
   }
  }
 ],
 "footer": {
  "brand": {
   "ar": "خدمة المساندة — ليكن نور",
   "en": "Support Service — Let there be light"
  },
  "tag": {
   "ar": "منصة لاستكشاف الكورسات التعليمية والتطويرية والتسجيل فيها",
   "en": "A place to discover and join our learning and development courses"
  },
  "links": [
   {
    "label": {
     "ar": "من نحن",
     "en": "About us"
    },
    "href": "/#about"
   },
   {
    "label": {
     "ar": "الافتتاح",
     "en": "Opening"
    },
    "href": "/#opening"
   },
   {
    "label": {
     "ar": "محتوانا",
     "en": "Our content"
    },
    "href": "/#content"
   },
   {
    "label": {
     "ar": "الكورسات",
     "en": "Courses"
    },
    "href": "/#courses"
   }
  ]
 },
 "themes": {
  "candle": {
   "ar": "وضع الشمعة",
   "en": "Candle mode"
  },
  "dark": {
   "ar": "الوضع الداكن",
   "en": "Dark mode"
  }
 }
} as const;
