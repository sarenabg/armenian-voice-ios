'use strict';

const EFFECTIVE_DATE = 'November 23, 2026';
const EFFECTIVE_DATE_HY = '2026 թ. նոյեմբերի 23';

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, (character) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  })[character]);
}

const isEmail = (value) => /^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']+$/.test(value);

/** Returns the policy page, or null until the operator's name and contact email are set. */
function renderPrivacyPolicy({ operator, contactEmail }) {
  const name = (operator || '').trim();
  const email = (contactEmail || '').trim();
  if (!name || !isEmail(email)) return null;

  const who = escapeHtml(name);
  const contact = `<a href="mailto:${escapeHtml(email)}">${escapeHtml(email)}</a>`;
  const elevenLabs = '<a href="https://elevenlabs.io/privacy-policy">ElevenLabs</a>';
  const google = '<a href="https://policies.google.com/privacy">Google</a>';

  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Armenian Voice Typing Privacy Policy</title>
<style>
:root { color-scheme: light dark; --ink: #2a1a1f; --muted: #6f5f63; --paper: #fff8f1; --accent: #a3213f; }
@media (prefers-color-scheme: dark) { :root { --ink: #f6ece6; --muted: #bdaeb0; --paper: #1d1416; --accent: #f08a9f; } }
body { margin: 0; background: var(--paper); color: var(--ink); font: 17px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
main { max-width: 680px; margin: 0 auto; padding: 32px 16px 56px; }
h1 { font-size: 30px; line-height: 1.2; margin: 0 0 6px; }
h2 { font-size: 20px; margin: 28px 0 6px; }
p, li { color: var(--ink); }
.date { color: var(--muted); margin: 0 0 20px; }
a { color: var(--accent); }
hr { border: 0; border-top: 1px solid var(--muted); opacity: .35; margin: 44px 0; }
</style>
</head>
<body>
<main>
<article lang="en">
<h1>Armenian Voice Typing Privacy Policy</h1>
<p class="date">Effective ${EFFECTIVE_DATE}. Operated by ${who}.</p>
<p>Armenian Voice Typing is an iPhone keyboard that turns spoken Armenian into text. It has no accounts, advertising, or tracking, and we do not sell personal data.</p>
<h2>Your voice</h2>
<p>After you give permission and tap the speak button, your audio is sent directly from your iPhone to ${elevenLabs} for transcription. If ElevenLabs is unavailable or its result cannot be used, the same audio is sent to the Gemini API from ${google}. Our servers do not receive or store your audio.</p>
<h2>AI text editing</h2>
<p>AI editing is off by default. If you turn it on, your dictated text passes through our service to the Google Gemini API for cleanup. Our service does not log or store that text.</p>
<h2>What you type</h2>
<p>Text you type with the keyboard keys is not collected or sent anywhere.</p>
<h2>Data our service keeps</h2>
<ul>
<li>A device security record: a hashed Apple App Attest key identifier, its public key, a request counter, and a daily usage count. It holds no name, email, or contact details. It is kept while the service operates.</li>
<li>Abuse limits: a daily count tied to a keyed hash of your network address. The hash changes every day, and the address itself is not stored in this record.</li>
<li>Technical logs: request times and outcomes, kept for up to 90 days. They do not contain your audio or dictated text.</li>
</ul>
<h2>Service providers</h2>
<p>ElevenLabs and Google process the data they receive to provide speech recognition and text editing, under their own terms and privacy policies, including their own retention rules. Microsoft Azure hosts our service.</p>
<h2>Your choices</h2>
<p>You can withdraw permission at any time in the app under Privacy. Voice input then stops, and normal typing keeps working. You can turn AI editing off at any time, and deleting the app removes its settings from your iPhone. For privacy questions or requests, contact ${contact}.</p>
<h2>Children</h2>
<p>The app is not directed to children under 13.</p>
<h2>Changes</h2>
<p>If this policy changes, we will update this page and its effective date, and ask for permission again if the way your voice is shared changes.</p>
</article>
<hr>
<article lang="hy">
<h1>Armenian Voice Typing-ի գաղտնիության քաղաքականություն</h1>
<p class="date">Գործում է ${EFFECTIVE_DATE_HY}-ից։ Օպերատոր՝ ${who}։</p>
<p>Armenian Voice Typing-ը iPhone-ի ստեղնաշար է, որը հայերեն խոսքը վերածում է տեքստի։ Այն չունի հաշիվներ, գովազդ կամ հետևում, և մենք անձնական տվյալներ չենք վաճառում։</p>
<h2>Ձեր ձայնը</h2>
<p>Երբ թույլտվություն եք տալիս և սեղմում եք խոսելու կոճակը, ձեր ձայնն ուղիղ ձեր iPhone-ից ուղարկվում է ${elevenLabs}-ին՝ տեքստի վերածելու համար։ Եթե ElevenLabs-ը հասանելի չէ կամ դրա արդյունքը հնարավոր չէ օգտագործել, նույն ձայնն ուղարկվում է ${google}-ի Gemini API-ին։ Մեր սերվերները ձեր ձայնը չեն ստանում և չեն պահում։</p>
<h2>AI խմբագրում</h2>
<p>AI խմբագրումը սկզբում անջատված է։ Եթե այն միացնեք, ձեր թելադրած տեքստը մեր ծառայության միջոցով ուղարկվում է Google Gemini API-ին՝ խմբագրման համար։ Մեր ծառայությունը այդ տեքստը չի գրանցում և չի պահում։</p>
<h2>Ստեղներով գրածը</h2>
<p>Ստեղնաշարի ստեղներով գրած տեքստը չի հավաքվում և ոչ մի տեղ չի ուղարկվում։</p>
<h2>Ինչ է պահում մեր ծառայությունը</h2>
<ul>
<li>Սարքի անվտանգության գրառում՝ Apple App Attest բանալու հեշավորված նույնացուցիչ, դրա հանրային բանալին, հարցումների հաշվիչ և օրական օգտագործման քանակ։ Այն չի պարունակում անուն, էլ. փոստ կամ կոնտակտային տվյալներ և պահվում է ծառայության գործելու ընթացքում։</li>
<li>Չարաշահման սահմանափակումներ՝ օրական քանակ՝ կապված ձեր ցանցային հասցեի գաղտնի բանալիով հեշի հետ։ Հեշը փոխվում է ամեն օր, իսկ բուն հասցեն այս գրառման մեջ չի պահվում։</li>
<li>Տեխնիկական գրանցումներ՝ հարցումների ժամանակն ու արդյունքը, որոնք պահվում են մինչև 90 օր։ Դրանք չեն պարունակում ձեր ձայնը կամ թելադրած տեքստը։</li>
</ul>
<h2>Ծառայություններ մատուցողներ</h2>
<p>ElevenLabs-ը և Google-ը ստացած տվյալները մշակում են խոսքի ճանաչման և տեքստի խմբագրման համար՝ իրենց պայմանների և գաղտնիության քաղաքականության համաձայն, ներառյալ տվյալների պահպանման իրենց կանոնները։ Մեր ծառայությունը տեղակայված է Microsoft Azure-ում։</p>
<h2>Ձեր ընտրությունը</h2>
<p>Կարող եք ցանկացած պահի չեղարկել թույլտվությունը հավելվածի «Գաղտնիություն» բաժնում։ Դրանից հետո ձայնային մուտքը կդադարի, իսկ սովորական գրելը կշարունակի աշխատել։ AI խմբագրումը կարող եք անջատել ցանկացած պահի, իսկ հավելվածը ջնջելիս դրա կարգավորումները կհեռացվեն ձեր iPhone-ից։ Գաղտնիության հարցերի կամ հարցումների համար գրեք ${contact} հասցեին։</p>
<h2>Երեխաներ</h2>
<p>Հավելվածը նախատեսված չէ 13 տարեկանից փոքր երեխաների համար։</p>
<h2>Փոփոխություններ</h2>
<p>Եթե այս քաղաքականությունը փոխվի, մենք կթարմացնենք այս էջը և դրա ամսաթիվը, իսկ եթե փոխվի ձեր ձայնի փոխանցման ձևը, կրկին թույլտվություն կխնդրենք։</p>
</article>
</main>
</body>
</html>`;
}

module.exports = { renderPrivacyPolicy };
