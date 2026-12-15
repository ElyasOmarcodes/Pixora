# PSD او Smart Object — څېړنه، اړتیاوې او پلان

دا سند د پیکسورا لپاره د Photoshop فایلونو (PSD/PSB) د راوړلو، سمولو او بېرته ثبتولو، او د Smart Object لایرونو بشپړ ډیزاین دی.

سرچینې: د Adobe د فایل فارمټ مشخصات (Photoshop File Formats Specification)، او دوه پرانیستې کتابتونونه چې د ازموینې لپاره مو کارولي: `ag-psd` (JavaScript) او `psd-tools` (Python). زموږ لیکنه پوره Dart ده، بهرني کتابتون نه کاروي.

---

## ۱. د PSD جوړښت (څه باید ولوستل شي)

| برخه | څه پکې دي | زموږ کار |
|---|---|---|
| Header | `8BPS`، نسخه (1=PSD، 2=PSB)، چینلونه، اندازه، Bit depth (1/8/16/32)، Color mode | ټول ملاتړ؛ 16/32-bit په 8-bit بدلېږي |
| Color mode data | د Indexed رنګ جدول | Indexed → RGB |
| Image resources | 1005 (DPI)، 1032 (لارښودونه)، 1039 (ICC)، 1036 (کوچنی انځور) | DPI او لارښودونه راوړو |
| Layer & mask info | د لایرونو ریکارډونه، د چینل ډاټا، Global mask، Additional info (`lnk2`، `Lr16`…) | لاندې جدول |
| Image data | ټول جوړ شوی انځور (composite) | که لایرونه نه وي، یا د «یو انځور» انتخاب |

### د لایر ریکارډ

- **Bounds:** top/left/bottom/right، او د چینلونو لیست (`0,1,2` = RGB، `-1` = شفافیت، `-2` = ماسک، `-3` = اصلي ماسک).
- **Blend mode:** ۲۸ کیلي (`norm`, `mul `, `scrn`, `over`, `sLit`, `lddg`, `pass` …) چې ټول زموږ له `PixBlendMode` سره برابرېږي.
- **نور ارزښتونه:** Opacity، Clipping، Flags (پټ، د شفافیت قفل)، Mask data (density، feather، disabled)، Blending ranges، او نوم.
- **کمپرېشن:** Raw، RLE (PackBits؛ په PSB کې 4-بایټه قطارونه)، او ZIP (له prediction سره او پرته؛ prediction په 16/32-bit کې بیلابېل دی).

### مهم Additional Layer Info بلاکونه

| کیلي | معنا | څنګه راوړو |
|---|---|---|
| `luni` | یونیکوډ نوم | د لایر نوم (پښتو نومونه سم) |
| `lsct` / `lsdk` | ګروپ (پرانیستی/تړلی/پای) | `GroupLayer` |
| `iOpa` | Fill opacity | `fillOpacity` |
| `lspf` | قفلونه | `locked` |
| `lyid` | د لایر ID | ساتل کېږي |
| `TySh` | **متن**: matrix، Descriptor، `EngineData` | د سمون وړ `TextLayer` |
| `SoLd` / `PlLd` / `SoLE` | **Smart Object**: UUID، څلور کونجونه، اندازه، warp، smart filters | `SmartObjectLayer` |
| `lnk2` / `lnkD` / `lnk3` | دننه شوي فایلونه (PSD، PNG، JPG، AI…) | د Smart Object منځپانګه |
| `lfx2` / `lmfx` | **Layer Styles** (Descriptor) | زموږ Effects |
| `SoCo` / `GdFl` / `PtFl` | Fill layers | شکل/رنګ |
| `vmsk` / `vsms` / `vogk` / `vstk` | Vector mask او شکلونه | `PathLayer` (د سمون وړ شکل) |
| `levl`, `curv`, `hue2`, `brit`… | Adjustment layers | لومړی پړاو: راپور (لاندې وګورئ) |
| `Lr16` / `Lr32` | د 16/32-bit فایلونو لایرونه | ملاتړ |

### Descriptor (د Photoshop عمومي جوړښت)

Descriptor د `TEXT`, `enum`, `long`, `doub`, `UntF`, `UnFl`, `bool`, `Objc`, `VlLs`, `tdta`, `obj `, `ObAr`, `type`, `alis`, `comp` او `Pth ` ډولونه لري. متن، سمارټ اوبجکټ او اغېزې ټول پرې ولاړ دي، نو بشپړ لوستونکی او لیکونکی یې جوړوو.

### EngineData (د متن انجن)

دا د PostScript په څېر متني جوړښت دی (`<< /Key value >>`، `[ ]`، او `(UTF-16 متن)`). له دې څخه دا شیان راوباسو:
- متن، فونټونه (`FontSet`)، `StyleRun` (فونټ، اندازه، رنګ، Tracking، Leading، Faux Bold/Italic، Underline، Strike) او `ParagraphRun` (Justification).
- `ShapeType` (point/box) او `BoxBounds`.

---

## ۲. Photoshop ته د بېرته ثبتولو (Export) اړتیاوې

1. **Header + resources:** RGB 8-bit (که اندازه له 30,000 px لویه وي، PSB)، DPI، لارښودونه.
2. **هر لایر** خپل پېکسلونه لري (پرته له اغېزو، که اغېزې په Layer Style بدلېدای شي). RLE کمپرېشن.
3. **متن:** `TySh` له EngineData سره، نو متن په فوټوشاپ کې هم د سمون وړ پاتې کېږي. پېکسلونه هم لیکل کېږي، نو تر سمون پورې بالکل زموږ په څېر ښکاري.
4. **ګروپونه:** `lsct` له پای نښې سره.
5. **ماسکونه:** چینل `-2`.
6. **اغېزې:**
   - Drop/Inner Shadow، Outer/Inner Glow، Bevel، Satin، Color/Gradient Overlay او Stroke د `lfx2` په توګه لیکل کېږي.
   - هغه اغېزې چې په فوټوشاپ کې ورته نشته (Glitch، Dispersion، 3D…) په پېکسلونو کې «پخېږي» (bake)، او بیا یې Layer Style نه لیکل کېږي.
7. **Smart Object:** `SoLd` + `PlLd` او په سند کې `lnk2`. منځپانګه یې یوه دننه PSD ده چې بیا همدې لیکونکي جوړه کړې. که منځپانګه نه وي بدله شوې، اصلي فایل هماغسې ساتل کېږي.
8. **Composite image:** ټول سند یو ځل رینډر کېږي، د هغو اپونو لپاره چې یوازې دا لولي.
9. **ازموینه:** هر خروجي فایل له `psd-tools` او `ag-psd` سره بېرته لوستل کېږي (لایرونه، متن، سمارټ اوبجکټ).

---

## ۳. Smart Object — ډیزاین

### د فوټوشاپ چلند چې باید ورته وي
- **غیر ویجاړونکی بدلون:** لوی، کوچنی، کوږ… اصلي کیفیت نه خرابېږي. موږ منځپانګه هر ځل په اړینه اندازه رینډر کوو، نو ویکټور/متن تل تېره وي.
- **Edit Contents:** منځپانګه په جلا ایډیټر کې خلاصېږي. د «بشپړ» په کېکاږلو، ټول instances تازه کېږي.
- **Duplicate:** instance جوړوي چې منځپانګه ورسره شریکه ده؛ یو سمول ټول بدلوي.
- **New Smart Object via Copy:** خپلواکه کاپي.
- **Replace Contents:** نوی انځور/PSD/پروژه، او بدلون یې ساتل کېږي.
- **Export Contents:** منځپانګه د PNG یا PSD په توګه.
- **Convert to Layers:** سمارټ اوبجکټ بېرته په عادي لایرونو بدلېږي (د هغه بدلون سره).
- **Rasterize:** په ساده انځور بدلول.
- **Smart Filters:** زموږ ټولې اغېزې پر سمارټ اوبجکټ غیر ویجاړونکې دي، او د ماسک سره کار کوي.
- **Convert to Smart Object:** یو یا څو ټاکل شوي لایرونه.

### د ډاټا ماډل
```
SmartObjectLayer extends Layer
  contentId      // شریک ID (instances یې یو شان لري)
  content        // PixDocument (خپل لایرونه، اندازه، شالید)
  sourceAsset?   // اصلي دننه فایل (د PSD له مخې)، د بېرته ثبتولو لپاره
  sourceName?    // د فایل نوم (مثلاً logo.psb)
```
- په پروژه کې منځپانګه **یو ځل** ثبتېږي (`smartObjects` نقشه)، او لایرونه یوازې ID ته اشاره کوي. انځورونه (assets) د اصلي پروژې په assets کې شریک دي.
- **رینډر:** منځپانګه د لایر په ځای کې د Picture په توګه رسمېږي (ویکټوري، تېره). درنه منځپانګه د `LayerRasterCache` له لارې cache کېږي.
- دننه Smart Objectونه (nested) هم ملاتړ لري.

### UI/UX
- **د لایرونو پینل:** د Smart Object نښه (په کوچني انځور کې 🗎 نښه). د instances شمېر ښودل کېږي.
- **د لایر مینو:**
  - Convert to Smart Object، Edit Contents، Replace Contents، Export Contents
  - New SO via Copy، Convert to Layers، Rasterize
- **Edit Contents:** هماغه پېژندل شوی ایډیټر، خو سرلیک یې «Smart Object: نوم» وي او «بشپړ» تڼۍ لري. شاته تګ پوښتي چې بدلونونه وساتل شي که نه.
- **له لایر پرته:** د یو لایر دوه ګونی ټک (double tap) پر Smart Object د منځپانګې ایډیټر خلاصوي، لکه فوټوشاپ.

---

## ۴. د PSD راوړلو UX

1. **د فایل ټاکل:** PSD له «پروژه خلاصول» یا له «Open with» (Android) څخه.
2. **د راوړلو پاڼه:**
   - **د سند معلومات:** اندازه، رنګ حالت، bit depth، د لایرونو شمېر، متنونه، سمارټ اوبجکټونه.
   - **انتخابونه:**
     - ◉ لایرونه د سمون وړ وساتل (سپارښتنه)
     - ○ یو انځور (flatten)
   - ☑ متن د سمون وړ وساتل (که فونټ نه وي، بدیل یې کارول کېږي)
3. **پرمختګ:** لوستل په جلا isolate کې کېږي، نو UI نه ځوړندېږي.
4. **راپور:** ورک فونټونه (او د فونټ وارد کولو تڼۍ)، نه ملاتړ شوي شیان (Adjustment layers، 3D، Video)، او هغه څه چې نږدې (approximate) راوړل شوي.

### کوم شي څنګه راوړل کېږي

| د PSD شی | په پیکسورا کې |
|---|---|
| Pixel layer | `RasterLayer` (PNG asset) |
| Group | `GroupLayer` (Pass-through → Normal، په راپور کې) |
| Text | `TextLayer`: فونټ، اندازه، رنګ، تراز، Tracking، Leading، Box. نور رنګونه/فونټونه د spans په توګه |
| Smart Object (PSD/PSB) | `SmartObjectLayer`؛ منځپانګه په بشپړه توګه راوړل کېږي (recursive) |
| Smart Object (PNG/JPG…) | `SmartObjectLayer` له یو انځوري لایر سره |
| Smart Object (AI/PDF/…) | `SmartObjectLayer` له لایر پېکسلونو سره؛ اصلي فایل ساتل کېږي |
| Solid / Gradient fill + vector mask | `PathLayer` یا شکل له رنګ/ګراډیېنټ سره |
| Layer mask | د ماسک bitmap stroke |
| Layer styles | زموږ Effects + Stroke |
| Adjustment layers | لومړی پړاو: نه راوړل کېږي، په راپور کې ښودل کېږي |
| CMYK سند | چاپ (CMYK) حالت + RGB ته د زموږ پروفایل سره بدلون |

---

## ۵. ستونزې او حل لارې

| ستونزه | حل |
|---|---|
| فونټ په تلیفون کې نشته | بدیل فونټ + راپور + د فونټ وارد کولو لاره. د PSD پېکسلونه د «انځور په توګه وساتئ» انتخاب لپاره شته |
| د فوټوشاپ او زموږ د متن انجن توپیر | متن د PSD د اصلي پېکسلونو د ځای له مخې کېښودل کېږي، نو ځای یې سم پاتې کېږي |
| لوی فایلونه (۱۰۰+ MB) | isolate، د حافظې حد، او د هر لایر جلا decode |
| Warp/Perspective پر سمارټ اوبجکټ | Affine برخه ساتل کېږي، او په راپور کې یادېږي |
| Pass-through ګروپونه | Normal ګروپ (توپیر یوازې د blend لرونکو ګروپونو لپاره) |
| په فوټوشاپ کې د Arabic/Pashto متن انجن | متن لیکل کېږي، خو د لوست لپاره په فوټوشاپ کې باید «World-Ready/Middle Eastern» انجن فعال وي |
| ناسم یا مات فایلونه | د هر لایر خطا یوازې هماغه لایر پرېږدي، او ټول فایل نه ماتوي |

---

## ۶. د کار پړاوونه

1. ✅ څېړنه او پلان (همدا سند)
2. **PSD لوستونکی:** binary reader، descriptor، EngineData، RLE/ZIP، 16-bit، CMYK، PSB
3. **SmartObjectLayer:** ماډل، JSON، رینډر، او ټول د لایر عملیات
4. **Importer:** PSD → PixDocument (متن، انځورونه، ګروپونه، ماسکونه، اغېزې، سمارټ اوبجکټونه)
5. **PSD لیکونکی:** متن، سمارټ اوبجکټ، ګروپونه، ماسکونه، اغېزې، composite
6. **UI:** د راوړلو پاڼه، راپور، د Smart Object مینو، Edit Contents ایډیټر، د PSD خروجي
7. **ازموینې:** د `ag-psd` جوړ شوي PSDونه (متن، SO، ګروپ، ماسک، اغېزې، CMYK، 16-bit)، او د خروجي بېرته لوستل په `psd-tools` او `ag-psd` کې
