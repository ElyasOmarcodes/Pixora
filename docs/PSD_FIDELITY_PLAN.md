# د PSD بشپړ وفاداري (Fidelity) — نقشه او پلان

موخه: هغه PSD چې په Photoshop کې جوړ شوی، په پیکسورا کې **همغسې** پرانیستل شي. متنونه متن پاتې شي، افیکټونه د سمون وړ وي، رنګونه او تنظیمات بدل نه شي. بیا چې ثبت شي، Photoshop یې هم بې تاوانه (lossless) پرانیزي.

سرچینې:
- Adobe Photoshop File Formats Specification (د `lfx2`، `TySh`، `SoLd`، `vstk` او د Adjustment لایرونو کیلي).
- د Photopea کړنلاره (لاندې ۱ برخه).
- د `ag-psd` او `psd-tools` کوډ.
- زموږ د ۶۵۵ PSD فایلونو ازموینه (corpus).

---

## ۱. Photopea څنګه دومره وفادار دی؟ (څېړنه)

PSD فایل د هر لایر **وروستی انځور له افیکټونو سره** نه ساتي. هغه یوازې دا شیان ساتي:
1. د لایر خپل پکسلونه (د متن لپاره د Photoshop رسم شوی متن، **بې له** Stroke/Shadow…)؛
2. د افیکټونو تنظیمات (`lfx2` descriptor)؛
3. د ټول سند یو جوړ شوی انځور (composite).

نو هر پروګرام چې افیکټونه سم ښيي، باید د Photoshop **همغه الګوریتمونه** بیا جوړ کړي. Photopea همدا کوي: Drop Shadow، Stroke، Bevel، Satin، Gradient، Pattern او Contour یې ټول د Photoshop د فورمول سره برابر بیا لیکلي. د متن لپاره هم په پیل کې د Photoshop ساتل شوي پکسلونه ښيي، او یوازې کله چې متن سم شي، بیا یې رسموي.

**زموږ لاره همدا ده:**
- **(الف) Look cache:** د Photoshop ساتل شوي پکسلونه د متن او Smart Object لپاره د «ښکارېدو حافظې» په توګه ساتو. لایر د سمون وړ پاتې کېږي، خو تر هغه چې کاروونکی یې بدل کړي، د Photoshop دقیق انځور ښيي. دې سره متن نور «انځور» نه کېږي او بڼه یې هم نه بدلېږي.
- **(ب)** د Photoshop هر افیکټ د هغه د فورمول سره برابر کوو (۴ برخه).
- **(ج)** هغه پرمختللي افیکټونه چې لا یې نه لرو (لکه Smart Filter، 3D، Pattern) د **پکسل** په بڼه دقیق راوړو. خو اصلي لایر یې د بیا ثبت لپاره ساتو، نو Photoshop ته بېرته بې تاوانه ځي.

---

## ۲. د ازموینې شمېرې (د لومړیتوب اساس)

د ۶۵۵ فایلونو د راوړلو ټولې یادښتونه:

| ستونزه | شمېر | لومړیتوب |
|---|---:|---|
| Pass-through ګروپونه | 102 | P1 |
| Pattern Overlay | 95 | P1 |
| Gradient Overlay (دقیقه بڼه) | 58 | P1 |
| Curves adjustment | 39 | P1 |
| Grayscale/CMYK/Lab رنګ اوښتون | 70 | P2 (شته، دقت زیاتول) |
| 16/32-bit | 50 | P3 (شته) |
| Posterize / Threshold / Hue-Sat / Brightness / Exposure / Levels | 26+22+21+19+17+14 | P1 |
| Pattern fill لایر (`PtFl`) | 22 | P1 |
| Vector تقریبونه / Dash | 15+5 | P2 |
| Color Overlay د Blend mode سره | 10 | P1 |
| Invert، Gradient Map، Vibrance، Color Balance، Selective Color، B&W، Channel Mixer، Photo Filter، Color Lookup | 7+5+3+3+2+2+2+2+2 | P2 |
| Smart Object ورک (linked file نشته) | 4 | P3 (پکسلونه ساتو) |
| Stroke (pattern / دوهم Stroke) | 3 | P2 |

**د کاروونکي ستونزه (افیکټ لرونکي متنونه انځور کېږي):** دا په هغو متنونو کې پېښېږي چې Smart Object ته اړول شوي وي (Smart Filter یا Warp ورسره وي)، یا Warp لرونکي متن وي. حل یې Look cache دی (۵ برخه).

---

## ۳. فونټونه — د Photoshop په څېر د اصلي نوم له مخې

**ستونزه:** اپلیکیشن د فونټ نوم د **فایل له نوم** څخه اخیست (`B_Nazanin_Bold.ttf` → `B Nazanin Bold`). خو PSD د فونټ **PostScript نوم** ساتي، لکه `BNazanin-Bold`. نو کاروونکي فونټ اضافه کړ، خو پروژې ویل چې فونټ نشته.

**حل (Photoshop همداسې کوي):**
1. د هر فونټ دننه `name` جدول لوستل کېږي (TTF/OTF/TTC):
   - nameID 1/16: Family؛
   - nameID 2/17: Style؛
   - nameID 4: Full name؛
   - nameID 6: PostScript name؛
   - د `OS/2` جدول څخه: وزن (usWeightClass) او Italic.
2. فونټ د خپل **اصلي Family** لاندې ثبتېږي. د یوې کورنۍ وزنونه (Regular، Bold…) یو ځای کېږي، او د متن د وزن سلایډر سم وزن غوره کوي.
3. د موندلو ترتیب:
   1. PostScript نوم (دقیق)؛
   2. Full name؛
   3. Family + Style؛
   4. Family؛
   5. **وروستی fallback:** د فایل نوم.

   زړې پروژې چې د فایل نوم یې ساتلی، هم کار کوي (alias).
4. ثبت: PSD ته د فونټ **رښتینی** PostScript نوم لیکل کېږي. که یو فونټ یوازې Regular ولري، بیا `-Bold` نه جوړېږي.

دروندوالی: د نوم جدول لوستل په هر فونټ کې له یو ملي ثانیې کم وخت نیسي. فونټ یو ځل په حافظه کې بارېږي، او alias یوازې یو نوم دی، بیا بار نه کېږي.

---

## ۴. افیکټونه (Layer Styles) — د Photoshop سره برابرول

| افیکټ | اوسنی حالت | څه پاتې دي |
|---|---|---|
| Drop Shadow | شته (angle، distance، spread، size، blend) | Contour، Noise، «Layer knocks out» |
| Inner Shadow | شته | Contour، Noise، Choke |
| Outer/Inner Glow | شته (fast/precise) | Gradient glow، Range/Jitter، Source center/edge |
| Bevel & Emboss | شته (5 سټایلونه) | Gloss contour، Texture |
| Satin | شته | Contour |
| Color Overlay | شته | **Blend mode** (P1) |
| Gradient Overlay | تقریبي | **ټول سټایلونه** (Linear/Radial/Angle/Reflected/Diamond)، Scale، Align with layer، Reverse، Offset، Dither (P1) |
| Pattern Overlay | نشته | **Pattern کتابتون له PSD (`Patt`/`Pat2`/`Pat3`) + Scale/Offset/Link** (P1) |
| Stroke | شته (Outside/Inside/Center، Gradient، Shape Burst) | **Pattern stroke**، Gradient Angle/Reflected، **کنجونه** (۶ برخه) |
| څو ځله یو افیکټ (`*Multi`) | یوازې لومړی | ټول (P2) |
| Blending Options | Fill opacity، Clip | Knockout، «Blend clipped as group»، «Layer mask hides effects»، Blend If (P2) |

**د دروندوالي قاعده:** هر نوی افیکټ باید:
- یا GPU shader وي (Gradient، Pattern، Color Overlay)؛
- یا په background job کې وي، cache ولري، او د قلم/سلایډر پر مهال یو ارزانه preview وښيي (Contour، Noise).

هر افیکټ ته د 2000×2000 لایر د وخت ازموینه کېږي.

---

## ۵. Look cache (د Photoshop پکسلونه تر سمون پورې)

- **متن:** که متن داسې شی ولري چې موږ یې ۱۰۰٪ نه رسموو، لکه Warp، Vertical، ورک فونټ یا Faux styles، نو:
  - متن د **متن لایر** په توګه راځي؛
  - خو د Photoshop پکسلونه ورسره ساتل کېږي او همغه ښودل کېږي؛
  - افیکټونه (Stroke، Shadow…) د دې پکسلونو له مخې جوړېږي؛
  - کله چې کاروونکی متن، فونټ یا اندازه بدله کړي، cache لرې کېږي او زموږ رسم پیل کېږي. حرکت، چورلول او Opacity cache نه ماتوي.
- **Smart Object د Smart Filter سره:** محتوا د سمون وړ پاتې کېږي. د فلټر وروسته د Photoshop پکسلونه ښودل کېږي. که محتوا بدله شي، هغه فلټرونه چې موږ یې لرو (Gaussian/Motion Blur، Noise، Sharpen…) بیا پلي کېږي.
- **بیا ثبت:** cache لرونکی لایر Photoshop ته د خپل **اصلي** ډاټا سره ځي، لکه اصلي `TySh` یا اصلي Smart Filter descriptor. نو Photoshop یې بې تاوانه پرانیزي.

دروندوالی: cache یو PNG/raw asset دی. رسمول یې یو `drawImage` دی، تر متن رسمولو هم ارزانه.

---

## ۶. د Stroke کنجونه (Corners)

Photoshop په Shape stroke کې درې کنجونه لري: **Miter** (تېز)، **Round** (ګرد)، **Bevel** (پرې شوی). د Layer Style بهرنی Stroke تل ګرد دی.

| ځای | Round | Miter | Bevel |
|---|---|---|---|
| Path/Shape (vector) | Skia `StrokeJoin.round` | `miter` + Miter limit | `bevel` |
| Text/Shape/Icon د Layer Stroke | vector outline، round | vector outline، miter | vector outline، bevel |
| پکسل لایرونه (انځور، ماسک یا فلټر لرونکي) | Euclidean distance (اوسنی) | — | — |

**PSD:**
- `vstk.strokeStyleLineJoinType` ↔ Path join (شته)؛
- د Layer Style Stroke → Round (د Photoshop چلند)؛
- بیا ثبت: Path ته `vstk`؛ Layer Stroke ته `FrFX`. FrFX کې د کنج انتخاب نشته؛ که کنج ګرد نه وي، Stroke په پکسل کې پخېږي.

دروندوالی: Vector کنجونه وړیا دي (یوازې د Paint یو بیرغ).

د پکسل لایرونو کنجونه تل ګرد دي، لکه د Photoshop Stroke style. ازموینه مو وکړه: د Chebyshev/city-block فاصله په ګردو څنډو کې د سټروک پلنوالی تر ۴۱٪ بدلوي، نو دا لاره مو پرېښوده. پینل دا خبره کاروونکي ته ښيي.

---

## ۷. Adjustment لایرونه (نوی لایر ډول)

نوی `AdjustmentLayer`: د خپل لاندې ټولو لایرونو (یا د Clip سره یوازې د یو لایر) رنګ بدلوي، او ماسک لري.
- **P1:** Curves، Levels، Hue/Saturation، Brightness/Contrast، Exposure، Posterize، Threshold، Invert.
- **P2:** Gradient Map، Vibrance، Color Balance، Selective Color، Black & White، Channel Mixer، Photo Filter.
- **P3:** Color Lookup (3D LUT)، او هغه LUT چې PSD کې ساتل شوی وي.

پلي کول: هر یو یو **color matrix** یا **256-ګامه LUT** دی، چې د GPU `ColorFilter`/shader په توګه چلېږي.
- اوسني Curves/Levels افیکټونه همدا الګوریتم لري، بیا کارول کېږي.
- دروندوالی: یوه saveLayer + یو shader.

## ۸. Pass-through ګروپونه

Photoshop کې ګروپ په Pass Through حالت کې جلا layer نه جوړوي: د دننه لایرونو Blend mode د ګروپ نه بهر لایرونو سره هم ګډېږي. اوس موږ ګروپ «Normal» کوو، نو Multiply/Screen لایرونه بدل ښکاري.

حل: د Pass-through ګروپ لایرونه مستقیم په والد canvas رسمېږي (بې له saveLayer). که ګروپ Opacity یا ماسک ولري، Photoshop هم isolate کوي. نو دا ارزانه دی او دروندوالی **کموي**.

## ۹. متن (TySh) — پاتې برخې

| تنظیم | حالت |
|---|---|
| مختلف رنګونه/وزنونه په یوه متن کې | شته (spans) |
| **مختلف اندازې** په یوه متن کې | P1 |
| Faux Bold / Faux Italic | P1 (Bold → stroke 0.04em، Italic → skew) |
| Baseline shift، Superscript، All Caps / Small Caps | P2 |
| Horizontal/Vertical scale | P2 |
| Paragraph indents، Space before/after | P2 |
| Warp text (Arc، Flag، Wave…) | P2 (۱۵ preset د mesh warp په توګه) + Look cache |
| Vertical text | P3 + Look cache |

## ۱۰. بیا ثبت (Lossless round-trip)

- هر هغه څه چې موږ یې نه پوهیږو، د لایر **خام بلاکونه** ساتل کېږي: Smart Filter، Blend If، Vector origination، Adjustment descriptors. که لایر بدل نه شي، همغه بلاکونه بېرته لیکل کېږي.
- Pattern کتابتون، ICC profile، Guides، Slices او Layer comps هم بېرته لیکل کېږي.
- ازموینه: Photoshop/psd-tools/ag-psd ته round-trip. که لایر بدل نه وي، باید پکسل-دقیق وي.

## ۱۱. پلي کولو ترتیب

1. **v0.37:**
   - فونټونه د اصلي نوم له مخې (۳)؛
   - Stroke کنجونه (۶)؛
   - Look cache (۵)؛
   - Pass-through (۸)؛
   - Color Overlay blend؛
   - Gradient Overlay بشپړ؛
   - Pattern Overlay + Pattern fill.
2. **v0.38:**
   - Adjustment لایرونه P1 (۷)؛
   - د متن اندازې، Faux Bold/Italic.
3. **v0.39:**
   - Adjustment P2؛
   - Multi-instance styles؛
   - Contour؛
   - Knockout / Blend clipped؛
   - Warp text presets.
4. **v0.40:**
   - Smart Filters (Gaussian/Motion blur، Noise، Sharpen…) د سمون وړ؛
   - د خامو بلاکونو round-trip.

هره مرحله: unit tests، د ۶۵۵ فایلونو corpus ازموینه، د وخت ازموینه، screenshot، او release.

### د v0.37 حالت (اندازه شوی)

د ۵۶۹ فایلونو د Photoshop د خوندي شوي composite سره منځنی توپیر (۰–۲۵۵):
**۱۶.۲ → ۱۲.۶**.

| برخه | مخکې | اوس |
|---|---|---|
| overlay-blend-mode (۴۸) | ۸۸۸ | ۷۸ |
| inner-effect-blend-mode (۳۸) | ۶۴۲ | ۳۰۷ |
| fill-scaled-blend (۱۵۷) | ۱۴۹۱ | ۱۲۱۶ |
| clipping-order (۳۴) | ۸۷۲ | ~۷۰۰ |
| gradient-geometry | ~۶ هر فایل | ~۰.۳ |
| pattern fill لایرونه | ۱۲۰ | ۰–۲.۳ |

پلي شوي: Gradient Overlay (ډول، زاویه، scale، offset، blend)، Color Overlay blend
modes، Pattern Overlay / Pattern fill / Pattern stroke د فایل د خپلو patterns
(`Patt`) نه، د Fill opacity سم چلند (overlays نه کمرنګه کوي)، د blend لایر
overlays د لاندې انځور سره ګډېږي، clip شوي blend لایرونه، pass-through ګروپونه
(د clip شویو لایرونو سره هم)، او د blend اوږده نومونه (`linearDodge`).

پاتې: Pattern Overlay په PSD export کې اوس پکسل کېږي (بڼه یې ساتل کېږي، خو په
Photoshop کې د pattern په توګه نه سمېږي)؛ "Transparency Shapes Layer" off.

### د Adjustment لایرونو حالت (اندازه شوی)

منځنی توپیر د ټولو ۵۶۹ فایلونو: **۱۲.۶ → ۹.۹**؛ د `adjustments` فولډر (۴۰ فایله):
**۱۵.۰ → ۸.۵**. د RGB فایلونه اوس نږدې دقیق دي (Curves ۰.۰۲، Invert ۰.۰۰،
Exposure ۰.۰۱، Threshold ۰.۰۱، Levels ۰.۳، Hue/Saturation Colorize ۰.۵).

پلي شوي (لوستل، انځورول، بېرته لیکل): Curves (`curv`)، Levels (`levl`)،
Hue/Saturation (`hue2`، د رنګ ساحې او Colorize سره)، Brightness/Contrast
(`brit` + `CgEd`، نوی او Legacy)، Exposure (`expA`)، Invert (`nvrt`)، Posterize
(`post`)، Threshold (`thrs`)، Gradient Map (`grdm`). د Photoshop فورمولونه
(psd-tools نه) د GPU په یوه shader کې: د هر چینل جدول، د روښانتیا جدول، یا ۳۳³
رنګ مکعب. Opacity، Fill، mask، blend mode، clip (د لاندې لایر سره)، pass-through
ګروپونه، او یو adjustment چې په بل adjustment clip وي.

پاتې حدود: په Grayscale او CMYK اسنادو کې Photoshop adjustment د هماغه رنګ په
فضا کې کوي، موږ یې په RGB کې کوو (توپیر ۱۰–۵۰)؛ Color Balance، Vibrance،
Selective Color، Channel Mixer، Photo Filter، Black & White او Color Lookup لا
نه لوستل کېږي (یادښت ورکول کېږي)؛ Gradient Map د midpoint او smoothness پرته.
فعالیت: هر adjustment د لاندې برخې یو raster او یو shader pass لري؛ په سکرین
کې پایله cache کېږي، نو د پاس لایرونو سمون یې نه بیا جوړوي.

## ۱۲. صادقانه حدود

- 3D لایرونه، Video timeline او Camera Raw فلټر: یوازې پکسل (Look cache).
- ځینې Photoshop فلټرونه (لکه Liquify، Oil Paint) موږ نه لرو: پکسل پاتې کېږي، خو اصلي ډاټا یې بېرته Photoshop ته ځي.
- د CMYK/Lab رنګ اوښتون: ICC پرته د Photoshop د ICC اوښتون سره ±2٪ توپیر لري.
