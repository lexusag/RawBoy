/**
 * Ukrainian text, keyed by the English string the code passes to `tr`: Android's `StringsUk.kt` (the shared looks, notes,
 * labels and help) plus the iPhone's own lines. Keep each line about as long as its English original; `%s` placeholders
 * stay in the same order. `tools/ios_camera_strings/check.mjs` compares this table with the `tr(…)` calls.
 */
let ukrainian: [String: String] = [
    "Long exposure %s% · tap to stop":
        "Довга витримка %s% · торкніться, щоб зупинити",
    "Timer · tap to cancel":
        "Таймер · торкніться, щоб скасувати",
    "Merging frames…":
        "Об’єднання кадрів…",
    "Saving %s…":
        "Збереження %s…",
    "Settings":
        "Налаштування",
    "Last photo":
        "Останнє фото",
    "Saving photos":
        "Збереження фото",
    "Saving photo…":
        "Збереження фото…",
    "Stop recording":
        "Зупинити запис",
    "Stop long exposure":
        "Зупинити довгу витримку",
    "Cancel timer":
        "Скасувати таймер",
    "Back camera":
        "Основна камера",
    "Selfie camera":
        "Камера для селфі",
    "Allow camera":
        "Дозволити камеру",
    "Camera unavailable":
        "Камера недоступна",
    "TRACKING  ✕":
        "СТЕЖЕННЯ  ✕",
    "AF LOCK  ✕":
        "AF ФІКС.  ✕",
    "AE/WB LOCK  ✕":
        "AE/WB ФІКС.  ✕",
    "AE/WB LOCK":
        "AE/WB ФІКС.",
    "Locks the exposure where it is, without changing EV; white balance stays automatic. AE LOCK ✕ at the top of the viewfinder releases it.":
        "Фіксує експозицію такою, як є, не змінюючи EV; баланс білого лишається автоматичним. AE ФІКС. ✕ угорі видошукача знімає фіксацію.",
    "Locks the exposure where it is, without changing Exposure; white balance stays automatic. AE LOCK ✕ (bottom right) releases it.":
        "Фіксує експозицію такою, як є, не змінюючи повзунок; баланс білого лишається автоматичним. AE ФІКС. ✕ (праворуч унизу) знімає фіксацію.",
    "Eye button (top left)":
        "Кнопка з оком (ліворуч угорі)",
    "Hold it to see the photo without the look.":
        "Утримуйте її, щоб побачити фото без обробки.",
    "AE LOCK  ✕":
        "AE ФІКС.  ✕",
    "WB LOCK  ✕":
        "WB ФІКС.  ✕",
    "Lock white balance":
        "Зафіксувати баланс білого",
    "Unlock white balance":
        "Розблокувати баланс білого",
    "Lock exposure":
        "Зафіксувати експозицію",
    "Unlock exposure":
        "Розблокувати експозицію",
    "Still finishing the last video, wait a moment":
        "Ще зберігається попереднє відео, зачекайте хвилину",
    "Unlock focus":
        "Розблокувати фокус",
    "Stop tracking":
        "Зупинити стеження",
    "Dismiss":
        "Закрити",
    "Resets %s":
        "Скидає «%s»",
    "Reset %s, now %s":
        "Скинути «%s», зараз %s",
    "Without look":
        "Без обробки",
    "Exposure":
        "Експозиція",
    "Warmth":
        "Теплота",
    "QR code":
        "QR-код",
    "Hide QR code":
        "Сховати QR-код",
    "Zoom in":
        "Наблизити",
    "Zoom %s times":
        "Збільшення %s×",
    "%s times":
        "%s×",
    "Zoom out":
        "Віддалити",
    "Start recording":
        "Почати запис",
    "Take a photo":
        "Зробити фото",
    "Record":
        "Запис",
    "Shutter":
        "Затвор",
    "Selected":
        "Вибрано",
    "Not selected":
        "Не вибрано",
    "PHOTO":
        "ФОТО",
    "VIDEO":
        "ВІДЕО",
    "Black and white":
        "Чорно-біле",
    "B&W":
        "Ч/Б",
    "Film stocks":
        "Плівки",
    "Filter":
        "Фільтр",
    "Filter, %s":
        "Фільтр, %s",
    "JPEG quality":
        "Якість JPEG",
    "HEIC quality":
        "Якість HEIC",
    "Save as HEIC":
        "Зберігати як HEIC",
    "About half a JPEG's size, 8-bit, no HDR gain map":
        "Приблизно вдвічі менше за JPEG, 8 біт, без HDR gain map",
    "JPEG (jpegli, 16-bit, 4:4:4)":
        "JPEG (jpegli, 16 біт, 4:4:4)",
    "Look strength":
        "Сила стилю",
    "%s px long side; off saves full size":
        "%s px по довшій стороні; вимкнено: повний розмір",
    "%s MP":
        "%s Мп",
    "Saved to Pictures/%s/RAW (with JPEG)":
        "Зберігається в Pictures/%s/RAW (разом із JPEG)",
    "RAW only, saved to Pictures/%s/RAW":
        "Лише RAW, зберігається в Pictures/%s/RAW",
    "%s random out of every %s shots":
        "%s випадкових з кожних %s знімків",
    "Frames":
        "Рамки",
    "Film border, shoot info or date stamp":
        "Плівкова рамка, дані зйомки або штамп дати",
    "Merge %s frames":
        "Об’єднувати %s кадрів",
    "Reset settings to defaults":
        "Скинути налаштування",
    "Reset settings to defaults?":
        "Скинути налаштування?",
    "Photo, capture, viewfinder and look settings return to their defaults. Learned camera calibration is kept.":
        "Налаштування фото, зйомки, видошукача й стилю повернуться до типових. Калібрування камери збережеться.",
    "Reset":
        "Скинути",
    "Cancel":
        "Скасувати",
    "Open-source licences":
        "Ліцензії відкритого коду",
    "Share device report":
        "Надіслати звіт про пристрій",
    "Detected: %s chip, %s %s":
        "Виявлено: чип %s, %s %s",
    "neutral (this phone hasn't been tested)":
        "нейтральний (цей телефон не перевірено)",
    " (chosen by hand)":
        " (вибрано вручну)",
    "Phone profile: %s":
        "Профіль телефона: %s",
    "A text file about this phone's cameras, GPU and video encoders, for tuning the camera to it. It goes only where you send it":
        "Текстовий файл про камери, GPU та відеокодери цього телефона, щоб налаштувати камеру під нього. Він іде лише туди, куди ви його надішлете",
    "Back":
        "Назад",
    "On":
        "Увімк.",
    "Off":
        "Вимк.",
    "Keep RAW (DNG)":
        "Зберігати RAW (DNG)",
    "Inactive (full sensor resolution)":
        "Неактивно (повна роздільність сенсора)",
    "Inactive (flash)":
        "Неактивно (спалах)",
    "Auto, merging (low light)":
        "Авто, об’єднує (мало світла)",
    "Auto, not merging (enough light)":
        "Авто, не об’єднує (досить світла)",
    "%s seconds":
        "%s с",
    "Self-timer":
        "Автоспуск",
    "%s seconds, inactive (full sensor resolution)":
        "%s с, неактивно (повна роздільність сенсора)",
    "%s seconds, %s":
        "%s с, %s",
    "light trails":
        "світлові сліди",
    "average":
        "усереднення",
    "Long exposure":
        "Довга витримка",
    "Flash off":
        "Спалах вимкнено",
    "Screen flash":
        "Спалах екраном",
    "Flash with focus light":
        "Спалах із підсвіткою фокусу",
    "Choose":
        "Вибрати",
    "Put on the slider":
        "Показати на повзунку",
    "Language":
        "Мова",
    "Interface language":
        "Мова інтерфейсу",
    "Phone":
        "Як на телефоні",
    "Photo":
        "Фото",
    "Smaller photos":
        "Менші фото",
    "Full sensor size: slower, no merging, viewfinder pauses":
        "Повний розмір сенсора: повільніше, без об’єднання, видошукач зупиняється",
    "Cameras without RAW":
        "Камери без RAW",
    "Shown; photos from them are lower quality":
        "Показано; фото з них нижчої якості",
    "Hidden; only cameras with RAW are listed":
        "Приховано; показано лише камери з RAW",
    "Show cameras without RAW?":
        "Показати камери без RAW?",
    "Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed JPEG. RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening already baked in. Burst merging, depth and flash are off on those cameras, and no DNG is kept.":
        "Деякі камери (часто ширококутна або фронтальна) не дають RAW, лише оброблений телефоном JPEG. RawBoy проявляє цей JPEG: якість нижча, ніж з RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. Об’єднання серії, глибина й спалах на цих камерах вимкнені, DNG не зберігається.",
    "Show them":
        "Показати",
    "Settings › Cameras without RAW (off by default) also lists the cameras that give no RAW, often the ultra-wide or the selfie camera. They save the phone's own JPEG, developed with the look like a JPEG in Auto: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening baked in. Exposure is set in the camera, so the phone keeps the highlights; the look's grain is halved. No DNG is kept for them, and burst merging, depth and flash are off.":
        "Налаштування › Камери без RAW (типово вимкнено) показує й камери, що не дають RAW, часто ширококутну або фронтальну. Вони зберігають власний JPEG телефона, проявлений зі стилем, як JPEG в Auto: якість нижча, ніж з RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. Експозиція задається в камері, тож телефон зберігає світла; зерно стилю вдвічі слабше. DNG для них не зберігається, а об’єднання серії, глибина й спалах вимкнені.",
    "%s has no RAW: photos are developed from the phone's JPEG, lower quality than RAW":
        "%s не має RAW: фото проявляються з JPEG телефона, якість нижча, ніж з RAW",
    "Keep raw (DNG)":
        "Зберігати RAW (DNG)",
    "Also save JPEG":
        "Також зберігати JPEG",
    "Save a developed JPEG alongside each DNG":
        "Зберігати проявлений JPEG поруч із кожним DNG",
    "Embedded preview":
        "Вбудоване прев’ю",
    "3000 px processed JPEG (quality 85) inside the DNG":
        "Оброблений JPEG 3000 px (якість 85) усередині DNG",
    "12 MP processed JPEG (quality 85) inside the DNG":
        "Оброблений JPEG 12 Мп (якість 85) усередині DNG",
    "Pure RAW: no embedded preview; skips develop when JPEG is off":
        "Чистий RAW: без вбудованого прев’ю; пропускає проявлення, коли JPEG вимкнено",
    "3000 px":
        "3000 px",
    "12 MP":
        "12 Мп",
    "Pure RAW":
        "Чистий RAW",
    "Lossy JPEG XL DNG":
        "DNG зі стисненням JPEG XL",
    "Much smaller, visually lossless; saving takes longer":
        "Набагато менший, візуально без втрат; зберігання триває довше",
    "Compress while charging":
        "Стискати під час заряджання",
    "Saves battery: DNGs stay full size until the phone charges":
        "Економить заряд: DNG лишаються повного розміру, доки телефон не заряджається",
    "HDR gain map":
        "Карта підсилення HDR",
    "Ultra HDR JPEGs with extra highlight range":
        "JPEG Ultra HDR із ширшим діапазоном світлих тонів",
    "Mirror selfies":
        "Дзеркальні селфі",
    "Save selfies mirrored, as the viewfinder shows them. Off: the true image":
        "Зберігати селфі дзеркально, як у видошукачі. Вимкнено: справжнє зображення",
    "Random light leak":
        "Випадкове засвічення плівки",
    "Adds a random film light leak (edge burn, blob, sprocket holes, rebate glow, flare or start of roll) to saved shots":
        "Додає до знімків випадкове засвічення плівки (край, пляма, перфорація, світіння рамки, відблиск або початок плівки)",
    "Frequency":
        "Частота",
    "Every shot":
        "Кожен знімок",
    "Short-side sprockets":
        "Перфорація на коротких краях",
    "Also generate sprocket holes on the short edges; off keeps them on the long edges only":
        "Малювати перфорацію і на коротких краях; вимкнено: лише на довгих",
    "Capture":
        "Зйомка",
    "Saving":
        "Збереження",
    "Less noise; hold still. Auto: low light only. Not with flash":
        "Менше шуму; тримайте міцно. Авто: лише за слабкого світла. Без спалаху",
    "Shutter sound":
        "Звук затвора",
    "Required by law in this region":
        "Обов’язковий за законом у цьому регіоні",
    "Geotag":
        "Геотег",
    "GPS position in the JPEG and DNG":
        "Позиція GPS у JPEG і DNG",
    "Track subject after tap":
        "Стежити за об’єктом після дотику",
    "Focus follows what you tapped":
        "Фокус іде за тим, чого ви торкнулися",
    "Grain":
        "Зерно",
    "Film grain on the viewfinder and photos":
        "Плівкове зерно у видошукачі й на фото",
    "QR codes":
        "QR-коди",
    "Tap to open a link, join Wi-Fi or copy":
        "Торкніться, щоб відкрити посилання, підключитися до Wi-Fi або скопіювати",
    "Video":
        "Відео",
    "Video quality":
        "Якість відео",
    "Higher quality uses more storage (1080p: 12 / 22 / 35 Mbit/s)":
        "Вища якість займає більше місця (1080p: 12 / 22 / 35 Мбіт/с)",
    "Higher quality uses more storage (4K: 30 / 50 / 80 Mbit/s)":
        "Вища якість займає більше місця (4K: 30 / 50 / 80 Мбіт/с)",
    "Low":
        "Низька",
    "Optimal":
        "Оптимальна",
    "High":
        "Висока",
    "Frame rate":
        "Частота кадрів",
    "24 fps for a cinema look; 30 fps for smoother motion":
        "24 к/с для кінематографічного вигляду; 30 к/с для плавнішого руху",
    "30 fps":
        "30 к/с",
    "24 fps":
        "24 к/с",
    "10-bit video":
        "10-бітне відео",
    "HLG10 capture and 10-bit HEVC for wider dynamic range and smoother gradients":
        "Захоплення HLG10 і 10-бітний HEVC для ширшого динамічного діапазону й плавніших градієнтів",
    "Flat video for grading":
        "Пласке відео для кольорокорекції",
    "No look: Apple Log, to grade on the web video page":
        "Без стилю: Apple Log, для кольорокорекції на веб-сторінці відео",
    "Video stabilization":
        "Стабілізація відео",
    "Standard: optical + electronic; Optical: lens only, no crop":
        "Стандартна: оптична + електронна; Оптична: лише об’єктив, без обрізання",
    "Optical: the lens's own, no crop; Off: tripod or gimbal":
        "Оптична: лише стабілізатор об’єктива, без обрізання; Вимк.: штатив або стабілізатор",
    "Optical":
        "Оптична",
    "Standard":
        "Стандартна",
    "Viewfinder":
        "Видошукач",
    "Zoom buttons":
        "Кнопки масштабу",
    "Zoom":
        "Масштаб",
    "Zoom mode":
        "Режим масштабу",
    "Zoom: pinch across lenses":
        "Масштаб: щипок між об'єктивами",
    "Lens switch":
        "Перемикання об'єктивів",
    "Lens switch: discrete lenses":
        "Перемикання об'єктивів: окремі об'єктиви",
    "Viewfinder helper only; does not affect the picture":
        "Лише допомога у видошукачі; на знімок не впливає",
    "Grid":
        "Сітка",
    "Keep screen on":
        "Не вимикати екран",
    "The phone doesn't lock by itself while the camera is open":
        "Телефон не блокується сам, поки відкрита камера",
    "Smudged lens warning":
        "Попередження про брудний об'єктив",
    "Tells you when the phone thinks the lens needs wiping":
        "Повідомляє, коли телефон вважає, що об'єктив треба протерти",
    "The lens looks smudged: wipe it":
        "Об'єктив виглядає забрудненим: протріть його",
    "Retry":
        "Повторити",
    "Level":
        "Рівень",
    "Histogram":
        "Гістограма",
    "Shutter speed and ISO":
        "Витримка й ISO",
    "What the photo will be shot at, in a corner of the viewfinder (always shown in Street mode)":
        "З якими параметрами буде знято фото, у куті видошукача (у вуличному режимі показується завжди)",
    "Opening the camera":
        "Відкриття камери",
    "Unlocked camera":
        "Камера на розблокованому телефоні",
    "Power button double press opens RawBoy Camera":
        "Подвійне натискання кнопки живлення відкриває RawBoy Camera",
    "Choose RawBoy Camera, then Always":
        "Виберіть RawBoy Camera, потім «Завжди»",
    "Lock screen camera":
        "Камера на екрані блокування",
    "Works on a locked phone":
        "Працює на заблокованому телефоні",
    "Remember camera & settings":
        "Пам’ятати камеру й налаштування",
    "Off: each start uses W, Yellow Portrait 400, default sliders":
        "Вимкнено: щоразу W, Yellow Portrait 400, типові повзунки",
    "Easy mode":
        "Простий режим",
    "COLOUR":
        "КОЛІР",
    "Big shutter and only the basics; the other settings wait":
        "Велика кнопка й лише основне; інші налаштування чекають",
    "Settings › Easy mode: a simple camera for someone who just wants photos. Only the picture, the lenses, RAW, Frames, the flash, Photo / Video, Colour or B&W (the default colour film, or the default black and white film) and a big shutter; no borders, light leaks, timer or Brightness and Warmth. Settings shows only a few choices then; switch Easy mode off there to get everything back as it was.":
        "Налаштування › Простий режим: проста камера для того, хто просто хоче фото. Лише зображення, об’єктиви, RAW, Рамки, спалах, Фото / Відео, Колір або Ч/Б (типова кольорова плівка або типова чорно-біла) й велика кнопка затвора; без облямівок, засвічень, таймера, Яскравості й Теплоти. Налаштування тоді показують лише кілька пунктів; вимкніть там Простий режим, щоб усе повернулося як було.",
    "Self-timer and long exposure":
        "Автоспуск і довга витримка",
    "Two buttons beside the Photo / Video switch":
        "Дві кнопки біля перемикача Фото / Відео",
    "Long exposure stacks as":
        "Довга витримка складається як",
    "5 to 60 s; use a tripod; not with flash or full sensor size. Timer: 2, 5 or 10 s":
        "5–60 с; потрібен штатив; без спалаху й повного розміру сенсора. Таймер: 2, 5 або 10 с",
    "Lighten (trails)":
        "Світліше (сліди)",
    "Average (water)":
        "Усереднення (вода)",
    "3840 × 2160; no RAW meanwhile; with motion data videos stay 1080p":
        "3840 × 2160; RAW тим часом недоступний; з даними руху відео лишається 1080p",
    "Highlight bracket in burst merge":
        "Брекетинг світлих ділянок у серії",
    "2 frames at −2 EV for +2 EV linear highlight headroom in 16-bit DNG; keeps normal look":
        "2 кадри на −2 EV для +2 EV лінійного запасу у світлих ділянках 16-бітного DNG; природний вигляд",
    "Save motion data with videos":
        "Зберігати дані руху з відео",
    "Whole 4:3 frame + a gyro file, to stabilize later":
        "Увесь кадр 4:3 + файл гіроскопа, щоб стабілізувати пізніше",
    "Show memory-hungry features":
        "Показувати ресурсомісткі функції",
    "This phone has %s MB of RAM, so merge, 4K, motion data and depth are hidden. Applies after a restart; showing them can close the camera":
        "У цьому телефоні %s МБ ОЗП, тому злиття кадрів, 4K, дані руху та глибина приховані. Діє після перезапуску; з ними камера може закриватися",
    "Continuous RAW ring buffer":
        "Безперервний буфер RAW-кадрів",
    "Zero-shutter-lag frame stacking; uses ~200 MB more RAM and more battery":
        "Стекінг кадрів без затримки затвора; потребує ~200 МБ ОЗП і більше заряду",
    "Turn on Merge frames above to use zero-shutter-lag stacking":
        "Увімкніть злиття кадрів вище, щоб використовувати стекінг без затримки затвора",
    "Viewfinder from RAW":
        "Видошукач із RAW",
    "Shows the sensor's raw data developed like the photo":
        "Показує сирі дані сенсора, оброблені так само, як фото",
    "Stabilize after recording":
        "Стабілізувати після запису",
    "Saves a steadied 16:9 copy (uses the 4:3 vertical margin) beside each video":
        "Зберігає поруч стабілізовану копію 16:9 (використовує вертикальний запас 4:3)",
    "Horizon lock":
        "Фіксація горизонту",
    "Levels sideways camera tilt using the accelerometer during stabilization":
        "Вирівнює бічний нахил камери за акселерометром під час стабілізації",
    "Save depth map in DNG":
        "Зберігати карту глибини в DNG",
    "For portrait blur in RawBoy Pro":
        "Для портретного розмиття в RawBoy Pro",
    "Depth from":
        "Глибина з",
    "Dual pixel: the sensor's focus pixels; AI: estimated from the photo":
        "Подвійні пікселі: пікселі фокусування сенсора; ШІ: оцінка за фото",
    "Depth sensor":
        "Датчик глибини",
    "Dual pixel":
        "Подвійні пікселі",
    "AI estimate":
        "Оцінка ШІ",
    "Calibrate dual-pixel distances":
        "Калібрувати відстані подвійних пікселів",
    "Calibrate dual-pixel distances again":
        "Ще раз калібрувати відстані подвійних пікселів",
    "Calibrated: this lens saves distances in millimetres":
        "Відкалібровано: цей об'єктив зберігає відстані в міліметрах",
    "Once, with ARCore and a moving phone; then the main lens saves distances in millimetres":
        "Один раз, з ARCore і телефоном у русі; потім основний об'єктив зберігає відстані в міліметрах",
    "Point the camera at a scene with near and far things (0.3 to 3 m), then move the phone slowly from side to side. Aim close and far now and then.":
        "Наведіть камеру на сцену з близькими й далекими предметами (від 0,3 до 3 м) і повільно ведіть телефон з боку в бік. Час від часу цільтеся ближче й далі.",
    "This phone's ARCore has no depth: calibration isn't possible here.":
        "ARCore на цьому телефоні не має глибини: калібрування тут неможливе.",
    "ARCore (Google Play Services for AR) isn't available: ":
        "ARCore (Сервіси Google Play для AR) недоступний: ",
    "This lens has no dual-pixel stream.":
        "Цей об'єктив не має потоку подвійних пікселів.",
    "The camera was taken by another app.":
        "Камеру забрав інший застосунок.",
    "The phone doesn't stream dual pixel next to ARCore.":
        "Телефон не передає подвійні пікселі разом з ARCore.",
    "Keep moving slowly. Samples: ":
        "Рухайте далі повільно. Зразки: ",
    "depth range: ":
        "діапазон глибини: ",
    "Aim at something nearer and something farther.":
        "Цільтеся на щось ближче й на щось далі.",
    "Calibrated. Photos on the main lens with Depth from: Dual pixel now save distances in millimetres.":
        "Відкалібровано. Фото з основного об'єктива з «Глибина з: Подвійні пікселі» тепер зберігають відстані в міліметрах.",
    "Calibration failed, try again with more near and far things: ":
        "Калібрування не вдалося, спробуйте ще раз з більшою кількістю близьких і далеких предметів: ",
    "Close":
        "Закрити",
    "Starting the camera…":
        "Запуск камери…",
    "Portrait":
        "Портрет",
    "Blurs the background of saved photos from a depth map (toggles Settings › Experimental › Save depth map in DNG and Generate portrait in camera together; Depth from picks how the depth is found). Lit when on; the focused subject stays sharp. Saving takes a few seconds longer.":
        "Розмиває фон збережених фото за картою глибини (перемикає разом Налаштування › Експериментальне › Зберігати карту глибини в DNG та «Генерувати портрет у камері»; «Глибина з» обирає, як знайти глибину). Світиться, коли ввімкнено; предмет у фокусі лишається різким. Збереження триває на кілька секунд довше.",
    "Generate portrait in camera":
        "Генерувати портрет у камері",
    "Blur the background of saved JPEGs with the depth map":
        "Розмиває фон збережених JPEG за картою глибини",
    "Take the phone for (debug)":
        "Вважати телефон за (налагодження)",
    "From the next start of the app. Calibration learned under another profile is kept apart":
        "З наступного запуску застосунку. Калібрування під іншим профілем зберігається окремо",
    "Frame":
        "Рамка",
    "Choose either a film frame or a date stamp":
        "Плівкова рамка або штамп дати",
    "Style":
        "Стиль",
    "Classic":
        "Класичний",
    "Red LED":
        "Червоний LED",
    "Date format":
        "Формат дати",
    "Auto colour":
        "Автоколір",
    "Pick the imprint colour from each photo's main colour; Color above is used when the picture has no clear colour":
        "Колір напису підбирається за основним кольором кожного фото; якщо в кадрі немає вираженого кольору, береться колір вище",
    "Auto colour is":
        "Автоколір",
    "Complementary":
        "Додатковий",
    "Matching":
        "Відповідний",
    "Flip info upside down":
        "Перевернути дані",
    "Rotate shoot info 180° like on real film":
        "Повернути дані зйомки на 180°, як на справжній плівці",
    "Time format":
        "Формат часу",
    "Shoot info (drag ≡ to reorder)":
        "Дані зйомки (перетягніть ≡, щоб змінити порядок)",
    "Date stamp":
        "Штамп дати",
    "Amber":
        "Бурштин",
    "Red":
        "Червоний",
    "Green":
        "Зелений",
    "Yellow":
        "Жовтий",
    "Orange":
        "Помаранчевий",
    "Auto":
        "Авто",
    "Frame #":
        "№ кадру",
    "Mode":
        "Режим",
    "Aperture":
        "Діафрагма",
    "Metering":
        "Замір",
    "Focal length":
        "Фокусна відстань",
    "Date":
        "Дата",
    "Time":
        "Час",
    "12h (AM/PM)":
        "12 год (AM/PM)",
    "24h":
        "24 год",
    "Shooting":
        "Зйомка",
    "Shutter or volume buttons":
        "Затвор або кнопки гучності",
    "Take a photo. It is saved as a JPEG developed with the look (and the DNG, if RAW is on).":
        "Зробити фото. Воно зберігається як JPEG зі стилем (і як DNG, якщо RAW увімкнено).",
    "Tap the viewfinder":
        "Торкніться видошукача",
    "Lock focus and exposure at that point. A tap elsewhere moves the lock there; AF LOCK ✕ at the top releases it.":
        "Зафіксувати фокус і експозицію в цій точці. Дотик деінде переносить фіксацію туди; щоб зняти, торкніться AF ФІКС. ✕ угорі.",
    "Drag the focus ring":
        "Перетягніть кільце фокуса",
    "Moves the focus point, with a magnified loupe; it focuses there when you let go.":
        "Переміщує точку фокуса зі збільшувальною лупою; фокус наводиться, коли відпустите.",
    "In Settings: the focus ring follows what you tapped (TRACKING ✕); back to autofocus once it's lost.":
        "У налаштуваннях: кільце фокуса стежить за тим, чого ви торкнулися (СТЕЖЕННЯ ✕); коли об’єкт втрачено, повертається автофокус.",
    "Press and hold":
        "Натисніть і утримуйте",
    "See the photo without the look.":
        "Побачити фото без стилю.",
    "UW · W · T":
        "UW · W · T",
    "Switch between the ultrawide, wide and telephoto lenses. The button next to the shutter switches to the selfie camera.":
        "Перемикання між надширококутним, широким і телеоб’єктивом. Кнопка біля затвора вмикає камеру для селфі.",
    "Pinch zoom & lenses":
        "Щипок і об'єктиви",
    "Pinch the viewfinder or tap the zoom pills (0.5, 1, 2, 5…) to zoom across lenses. Uses the larger main sensor up to telephoto (with 48 MP ProRAW sensor crop on 48 MP sensors) and sticks to the wider-aperture lens in low light; saved DNGs stay full-sensor. Settings › Zoom mode switches between Zoom (default) and classic discrete Lens switch (UW · W · T). The camera button under the shutter, right of PHOTO / VIDEO, switches to the selfie camera.":
        "Зведіть пальці на видошукачі або торкніться кнопок масштабу (0,5, 1, 2, 5…), щоб плавно змінювати масштаб між об'єктивами. До телеоб'єктива використовується більший основний сенсор (на 48-мегапіксельних сенсорах — із кадруванням сенсора 48 MP ProRAW), а за слабкого світла лишається світліший об'єктив; збережені DNG завжди повнокадрові. У Налаштування › Режим масштабу можна обрати Масштаб (типово) або класичне перемикання об'єктивів (UW · W · T). Кнопка камери під затвором, праворуч від PHOTO / VIDEO, перемикає на селфі-камеру.",
    "Zoom 1-10×":
        "Масштаб 1–10×",
    "For seeing something far away: pinch the viewfinder, or switch on Settings › Zoom buttons for + and − in the bottom right corner (hold to keep zooming). Tap the number between them to jump 1×, 2×, 5×, 10× and back to 1×. It zooms the viewfinder only: photos are still taken of the whole frame.":
        "Щоб роздивитися щось далеке: розведіть пальці на видошукачі або ввімкніть Налаштування › Кнопки масштабу, щоб у правому нижньому куті з’явилися + і − (утримуйте, щоб масштабувати далі). Торкніться числа між ними, щоб перейти на 1×, 2×, 5×, 10× і знову 1×. Масштабується лише видошукач: фото завжди робиться з усього кадру.",
    "Thumbnail":
        "Мініатюра",
    "Opens your recent photos and videos inside the camera, with pinch-to-zoom, EXIF info, sharing, deletion, a grid view and a button to open in Photos (over the lock screen, only shots from this session).":
        "Відкриває нещодавні фото та відео всередині камери: масштабування щипком, дані EXIF, надсилання, видалення, сітка та кнопка переходу в Галерею (на екрані блокування — лише кадри цієї сесії).",
    "Point the camera at one: a bar above the lenses shows what it holds. Tap it to open the link, join the Wi-Fi network or copy the text; ✕ hides it. Settings › QR codes turns it off.":
        "Наведіть камеру на код: смуга над кнопками об’єктивів покаже, що в ньому. Торкніться її, щоб відкрити посилання, підключитися до Wi-Fi або скопіювати текст; ✕ ховає її. Вимкнути можна в Налаштування › QR-коди.",
    "Look":
        "Стиль",
    "Film button":
        "Кнопка «Плівка»",
    "Look menu":
        "Меню стилів",
    "Exposure compensation, as on a camera in P mode: −3 to +3 EV in thirds of a stop. The camera still meters the scene, and the viewfinder shows the change at once; the photo is then shot brighter or darker (a longer exposure or a higher ISO for +, a lower ISO or a faster shutter for −), so a brighter photo has cleaner shadows and a darker one keeps more of the highlights. Warmth: warmer or cooler. Double-tap a slider to reset it. How much of the look the photo gets (Strength) is in Settings.":
        "Експокорекція, як у камери в режимі P: від −3 до +3 EV третинами ступеня. Камера й далі вимірює сцену, а видошукач одразу показує зміну; фото знімається світлішим або темнішим (довша витримка чи вище ISO для +, нижче ISO чи коротша витримка для −), тож світліше фото має чистіші тіні, а темніше зберігає більше світлих ділянок. Теплота: тепліше чи холодніше. Двічі торкніться повзунка, щоб скинути. Скільки стилю отримає фото (Сила), налаштовується в Налаштуваннях.",
    "Phone held sideways":
        "Телефон горизонтально",
    "The controls move to the right, under your thumb: the shutter in the middle of the edge, a tall slider beside it, and E and W (F, the filter, in B&W) to pick what the slider changes, with the lenses in a column beside them. Double-tap a letter or the slider to reset it. RAW, Frames, Portrait, Burst, Flash, ? and Settings are at the left.":
        "Елементи керування переходять праворуч, під великий палець: затвор посередині краю, поруч високий повзунок, а E і W (F, фільтр, у Ч/Б) обирають, що він змінює; кнопки об’єктивів стоять колонкою поряд. Двічі торкніться літери або повзунка, щоб скинути. RAW, Рамки, Портрет, Серія, Спалах, ? і Налаштування зліва.",
    "Top bar":
        "Верхня панель",
    "Photo / Video (under the picture)":
        "Фото / Відео (під зображенням)",
    "AE/WB LOCK (bottom right)":
        "AE/WB ФІКС. (внизу праворуч)",
    "Holds the current exposure and white balance in both photo and video modes, independently of focus lock. Tap AE/WB LOCK ✕ or switch lenses to release it.":
        "Утримує поточну експозицію та баланс білого у фото- і відеорежимі, незалежно від фіксації фокусу. Торкніться AE/WB ФІКС. ✕ або змініть об’єктив, щоб зняти.",
    "The PHOTO and VIDEO pill above the shutter, or swipe sideways on the shutter area (left for video). Switches to video: the shutter becomes a red record button and the picture is recorded with the look on it, 1080p (or 4K in Experimental) at 24 or 30 fps with stereo sound, into Movies/RawBoy Camera. Where supported, 10-bit HLG10 capture and 10-bit HEVC preserve wider dynamic range and cleaner gradients, and Exposure drives the camera's hardware AE directly without auto-exposure pumping. Lens and camera can't change while recording; leaving the app stops it. AE/WB LOCK (bottom right) holds the exposure and white balance and a tap on the picture locks focus, each on its own. Settings › Video quality picks Low, Optimal or High. Settings › Flat video for grading records Apple Log without the look, to grade later. Settings › Video stabilization chooses Standard (hardware optical + electronic), Optical (lens only, no crop) or Off. On long takes the screen dims and preview throttles if the phone warms up, and stops cleanly before overheating or filling storage. The first recordings on a phone may start a moment later while the camera finds a way to record on it; on some phones the viewfinder then restarts once and asks to press record again.":
        "Перемикач ФОТО і ВІДЕО над затвором або проведіть убік по області затвора (ліворуч — відео). Перемикає на відео: затвор стає червоною кнопкою запису, а картинка записується зі стилем, 1080p (або 4K в Експериментальному) з частотою 24 або 30 к/с зі стереозвуком, у Movies/RawBoy Camera. Де підтримується, захоплення 10-біт HLG10 і 10-біт HEVC зберігають ширший динамічний діапазон і плавніші градієнти, а Експозиція керує апаратною AE камери напряму без стрибків автоекспозиції. Під час запису не можна змінити об’єктив і камеру; вихід із застосунку зупиняє запис. AE/WB ФІКС. (внизу праворуч) утримує експозицію та баланс білого, а дотик до картинки фіксує фокус, кожне окремо. Налаштування › Якість відео: низька, оптимальна або висока. Налаштування › Пласке відео для кольорокорекції записує Apple Log без стилю, щоб обробити пізніше. Налаштування › Стабілізація відео обирає Стандартну (апаратна оптична + електронна), Оптичну (лише об’єктив, без обрізання) або Вимк. Під час довгих записів екран приглушується, а прев’ю зменшує частоту при нагріві, і запис акуратно зупиняється перед перегрівом чи заповненням пам’яті. Перші записи на телефоні можуть починатися із затримкою, поки камера шукає спосіб запису; на деяких телефонах видошукач один раз перезапускається і просить знову натиснути запис.",
    "RAW":
        "RAW",
    "Save raw DNG only by default (lit), with a processed JPEG preview embedded inside the DNG (3000 px at quality 85 by default; 12 MP or Pure RAW in Settings). Enable Settings › Also save JPEG to save a standalone JPEG alongside the DNG. Struck through: JPEG only.":
        "Типово зберігає лише RAW DNG (світиться) із вбудованим обробленим JPEG-прев’ю всередині DNG (типово 3000 px, якість 85; у налаштуваннях можна обрати 12 Мп або Чистий RAW). Увімкніть Налаштування › Також зберігати JPEG, щоб зберігати окремий JPEG поруч із DNG. Закреслено: лише JPEG.",
    "Burst (stacked frames)":
        "Серія (складені кадри)",
    "Merge 8 frames into each shot without flash for less noise. Tap to cycle On, Auto (small A: merges in low light only; the default) and Off. Coloured when the next shot will merge, gray when it won't. Same as the Settings choice.":
        "Об’єднує 8 кадрів в один знімок без спалаху для меншого шуму. Торкніться, щоб перемикати: Увімк., Авто (мала A: об’єднує лише за слабкого світла; типово) і Вимк. Кольорова, коли наступний знімок об’єднуватиме, сіра, коли ні. Те саме, що вибір у Налаштуваннях.",
    "Flash":
        "Спалах",
    "Turns Focus-flash on or off: the light comes on to help focusing, then the flash fires. On the selfie camera it lights the screen: a bright frame around the picture, with the screen at full brightness, for the moment of the shot.":
        "Вмикає або вимикає спалах із підсвіткою фокусу: світло вмикається, щоб допомогти навести фокус, потім спрацьовує спалах. На камері для селфі світиться екран: яскрава рамка навколо картинки з екраном на повну яскравість на мить знімка.",
    "Timer and long exposure (Experimental)":
        "Таймер і довга витримка (експериментально)",
    "Turn on Settings › Experimental features to get two more buttons beside the Photo / Video switch, under the picture. Timer: Off, 2, 5 or 10 s; the shutter counts down first so the phone can settle on a tripod, and pressing it again cancels. Long exposure: Off, 5, 10, 30 or 60 s of frames stacked into one photo, like an ND filter; the shutter stops it early. Settings picks Average (smooth water and clouds) or Lighten (light and star trails). Use a tripod; not used with flash or the full sensor resolution.":
        "Увімкніть Налаштування › Експериментальні функції, щоб з’явилися ще дві кнопки біля перемикача Фото / Відео під зображенням. Таймер: вимк., 2, 5 або 10 с; затвор спершу відлічує, щоб телефон заспокоївся на штативі, повторне натискання скасовує. Довга витримка: вимк., 5, 10, 30 або 60 с кадрів, складених в одне фото, як ND-фільтр; затвор зупиняє її раніше. У налаштуваннях можна вибрати «Усереднення» (гладка вода й хмари) або «Світліше» (сліди світла й зірок). Потрібен штатив; не працює зі спалахом і повною роздільністю сенсора.",
    "Save as HEIC (only on phones with a hardware HEIC encoder: about half a JPEG's size), JPEG quality, Look strength, Smaller photos, 50 MP / 48 MP (full sensor resolution on lenses that offer it; single frame, slower to save), Merge 8 frames (On, Auto or Off; each shot merges a burst of raws: less noise; hold still), Geotag (saves where each photo was taken; asks for location access when turned on), HDR gain map (Ultra HDR JPEGs: extra highlight range on HDR screens, off by default), Frames (Off by default, Date stamp in DD MM 'YY / 'YY MM DD / MM DD 'YY, or Pentax 645 film rebate with today's frame #, mode, shutter speed, aperture, EV, metering and focal length; both render in black and white in B&W mode), Grain (on by default), QR codes (on by default), Grid (a 3 x 3 grid over the viewfinder, off by default), Keep screen on (off by default; the phone doesn't lock while the camera is shown), Level (a line that turns yellow when the phone is straight, off by default), Histogram (live red, green and blue levels in a corner of the viewfinder), Remember camera & settings, Reset settings to defaults (keeps learned camera calibration), the phone profile (near the end: the chip and model detected and whether the camera has numbers tuned for it or the neutral profile for a phone nobody has tested), Share device report (a text file about this phone's cameras, GPU and video encoders for tuning the camera to it; it goes only where you send it), Collect tuning data (keeps a small copy of the viewfinder and of the photo for the next 10 shots, with the camera's log; Share tuning data sends them with the device report as one file, Delete removes them) and the licences.":
        "Зберігати як HEIC (лише на телефонах з апаратним кодувальником HEIC: приблизно вдвічі менше за JPEG), Якість JPEG, Сила стилю, Менші фото, 50 Мп / 48 Мп (повна роздільність сенсора на об’єктивах, що її мають; один кадр, зберігається довше), Об’єднувати 8 кадрів (Увімк., Авто або Вимк.; кожен знімок об’єднує серію raw: менше шуму; тримайте міцно), Геотег (зберігає, де зроблено фото; просить доступ до геолокації під час вмикання), Карта підсилення HDR (JPEG Ultra HDR: ширший діапазон світлих тонів на HDR-екранах, типово вимкнено), Рамки (типово вимкнено; штамп дати у форматі ДД ММ 'РР / 'РР ММ ДД / ММ ДД 'РР або плівкова рамка Pentax 645 із сьогоднішнім № кадру, режимом, витримкою, діафрагмою, EV, замірем і фокусною відстанню; в режимі Ч/Б обидві чорно-білі), Зерно (типово ввімкнено), QR-коди (типово ввімкнено), Сітка (сітка 3 × 3 на видошукачі, типово вимкнено), Рівень (лінія, що жовтіє, коли телефон рівно, типово вимкнено), Гістограма (живі рівні червоного, зеленого й синього в куті видошукача), Пам’ятати камеру й налаштування, Скинути налаштування (зберігає калібрування камери), профіль телефону (ближче до кінця: виявлений чип і модель та чи має камера підібрані для нього числа, чи нейтральний профіль для непротестованого телефону), Надіслати звіт про пристрій (текстовий файл про камери, GPU і відеокодери телефону для налаштування камери; надсилається лише туди, куди ви його відправите), Зібрати дані для налаштування (зберігає невеликі копії видошукача й фото для наступних 10 знімків разом із журналом камери; «Надіслати дані» відправляє їх разом зі звітом про пристрій одним файлом, «Видалити» стирає їх) і ліцензії.",
    "No microphone access: videos will have no sound":
        "Немає доступу до мікрофона: відео буде без звуку",
    "Not enough storage space to record video":
        "Недостатньо вільного місця для запису відео",
    "Phone is hot":
        "Телефон нагрівся",
    "Phone is too hot: recording stopped":
        "Телефон перегрівся: запис зупинено",
    "Low battery: recording stopped":
        "Низький заряд батареї: запис зупинено",
    "Storage full: recording stopped":
        "Пам’ять заповнена: запис зупинено",
    "Could not start recording: %s":
        "Не вдалося почати запис: %s",
    "Video is set up for this phone: the viewfinder restarts once. Press record again":
        "Відео налаштовано для цього телефона: видошукач один раз перезапуститься. Натисніть запис ще раз",
    "Video recording doesn't work on this phone (%s)":
        "Запис відео не працює на цьому телефоні (%s)",
    "Nothing was recorded":
        "Нічого не записано",
    "Nothing was recorded: the camera sent no frames":
        "Нічого не записано: камера не передала кадрів",
    "No motion data for this video (no gyroscope or no room)":
        "Немає даних руху для цього відео (немає гіроскопа або місця)",
    "the encoder's surface was lost":
        "втрачено поверхню кодера",
    "the video encoder failed":
        "збій відеокодера",
    "Recording stopped: %s":
        "Запис зупинено: %s",
    "4K isn't available on this lens: recording 1080p":
        "4K недоступне на цьому об'єктиві: запис у 1080p",
    "%s. Video saved to Movies/%s":
        "%s. Відео збережено в Movies/%s",
    "Video saved to Movies/%s; stabilizing a copy…":
        "Відео збережено в Movies/%s; стабілізація копії…",
    "Video saved to Movies/%s (motion data saved too)":
        "Відео збережено в Movies/%s (дані руху теж)",
    "Video saved to Movies/%s":
        "Відео збережено в Movies/%s",
    "Geotagging turned off: no location access":
        "Геотег вимкнено: немає доступу до геолокації",
    "Camera: %s":
        "Камера: %s",
    "Subject lost: autofocus":
        "Об’єкт втрачено: автофокус",
    "No location access: photos aren't geotagged":
        "Немає доступу до геолокації: фото без геотега",
    "Capture failed: %s":
        "Не вдалося зняти: %s",
    "Could not make the device report":
        "Не вдалося створити звіт про пристрій",
    "No app to share the report with":
        "Немає застосунку, щоб надіслати звіт",
    "Password copied: choose %s in Wi-Fi settings":
        "Пароль скопійовано: виберіть %s у налаштуваннях Wi-Fi",
    "Choose %s in Wi-Fi settings":
        "Виберіть %s у налаштуваннях Wi-Fi",
    "Copied":
        "Скопійовано",
    "Collecting tuning data: %s more. ":
        "Збір даних для налаштування: ще %s. ",
    "Take photos as usual: indoors and outdoors, with each lens and the selfie camera":
        "Знімайте як завжди: у приміщенні й надворі, кожним об’єктивом і камерою для селфі",
    "Stop collecting":
        "Зупинити збір",
    "Collect tuning data":
        "Зібрати дані для налаштування",
    "Keeps a small copy of the viewfinder and of the photo for the next %s shots, with the camera's log, so the camera can be tuned to this phone without having it. Nothing leaves the phone until you share it":
        "Зберігає невеликі копії видошукача й фото для наступних %s знімків разом із журналом камери, щоб налаштувати камеру під цей телефон, не маючи його. Нічого не залишає телефон, доки ви не поділитеся",
    "Share tuning data (%s)":
        "Надіслати дані (%s)",
    "Delete":
        "Видалити",
    "Could not make the tuning data file":
        "Не вдалося створити файл даних",
    "Share tuning data":
        "Надіслати дані для налаштування",
    "No app to share the file with":
        "Немає застосунку, щоб надіслати файл",
    "STREET":
        "ВУЛИЦЯ",
    "Switch to full camera":
        "Перейти до повної камери",
    "Street mode":
        "Вуличний режим",
    "Instant pocket camera: Colour or B&W, Snap Focus, single-frame ZSL":
        "Миттєва кишенькова камера: Колір або Ч/Б, Snap Focus, миттєвий ZSL-кадр",
    "Power double-press opens Street":
        "Подвійне натискання живлення відкриває вуличний режим",
    "Double-pressing the power button launches straight into Street mode":
        "Подвійне натискання кнопки живлення одразу запускає вуличний режим",
    "Power double-press camera":
        "Камера на подвійне натискання",
    "Which camera opens on a power-button double press":
        "Яка камера відкривається подвійним натисканням живлення",
    "Selected camera":
        "Вибрана камера",
    "Last opened":
        "Остання відкрита",
    "Camera":
        "Камера",
    "Selfie":
        "Селфі",
    "Selfie %s":
        "Селфі %s",
    "Snap focus":
        "Зонний фокус (Snap Focus)",
    "Fixed zone focus distance for 0 ms focus lag; AF uses continuous autofocus":
        "Фіксована відстань фокусування без затримки; AF — неперервний автофокус",
    "Approximate zone focus (this lens is uncalibrated); AF uses continuous autofocus":
        "Приблизний зонний фокус (об'єктив не калібрований); AF — неперервний автофокус",
    "Near":
        "Близько",
    "Mid":
        "Середньо",
    "Far":
        "Далеко",
    "Min shutter speed":
        "Мін. витримка",
    "Freezes moving street subjects by raising ISO when light drops":
        "Заморожує рухомих людей, підвищуючи ISO при нестачі світла",
    "Tap viewfinder to shoot":
        "Торкання видошукача знімає",
    "Tap anywhere on the frame to shoot; off taps to focus":
        "Торкніться будь-де на кадрі для знімка; вимк. — фокусування торканням",
    "Instant capture (ZSL)":
        "Миттєвий кадр (ZSL)",
    "Zero-shutter-lag 3-frame RAW buffer (~65 MB RAM)":
        "Буфер на 3 RAW-кадри без затримки затвора (~65 МБ ОЗП)",
    "3 × 3 lines over the viewfinder":
        "Сітка 3 × 3 поверх видошукача",
    "Horizon line over the viewfinder":
        "Лінія горизонту поверх видошукача",
    "Double-press the power button (with RawBoy Camera as the default camera), use the Street shortcut or Quick Settings tile, or turn on Settings › Street mode. Opens the W camera by default on a power double-press (change to Last opened or another lens in Settings › Power double-press camera). Starts momentarily with Easy mode's Colour or B&W look, Snap Focus (AF, 1.5m, 2.5m, 5m or ∞ for zero focus lag), minimum shutter speed floor, single-frame ZSL and an oversized shutter. Tap the amber STREET badge to switch to the full camera.":
        "Двічі натисніть кнопку живлення (якщо RawBoy Camera — камера за замовчуванням), скористайтеся ярликом «Вулиця», плиткою швидких налаштувань або увімкніть Налаштування › Вуличний режим. За подвійним натисканням живлення типово відкривається камера W (можна змінити на «Остання відкрита» або інший об’єктив у Налаштування › Камера на подвійне натискання). Запускається миттєво з виглядом Колір або Ч/Б, зонним фокусом Snap Focus (AF, 1.5m, 2.5m, 5m або ∞ без затримки фокусування), мінімальною витримкою, миттєвим ZSL-кадром і великою кнопкою затвора. Торкніться бурштинового значка ВУЛИЦЯ, щоб перейти до повної камери.",
    "Next stock":
        "Наступна плівка",
    "Previous stock":
        "Попередня плівка",
    "Film stock, %s":
        "Плівка, %s",
    "Open":
        "Відкрито",
    "Closed":
        "Закрито",
    "All":
        "Усі",
    "Done":
        "Готово",
    "Natural":
        "Природний",
    "Colour negative":
        "Кольоровий негатив",
    "Negative":
        "Негатив",
    "Cinema print":
        "Кіноплівка",
    "Cinema":
        "Кіно",
    "Slide":
        "Слайд",
    "Color":
        "Колір",
    "Colour":
        "Колір",
    "Experimental":
        "Експериментальні",
    "Black & white":
        "Чорно-білі",
    "Auto develop, no film look":
        "Автопроявлення, без стилю плівки",
    "Soft skin tones, wide latitude":
        "М’які тони шкіри, широка широта",
    "Warm shadows, punchier grain":
        "Теплі тіні, виразніше зерно",
    "Warm shadows, faster film grain":
        "Теплі тіні, зерно високочутливої плівки",
    "Rich reds and blues, fine grain":
        "Насичені червоні й сині, дрібне зерно",
    "Rich reds and blues, crisp detail":
        "Насичені червоні й сині, чітка деталізація",
    "Golden sunlit cast, warm mids":
        "Золотистий сонячний відтінок, теплі півтони",
    "Golden sunlit warmth, gentle vignette":
        "Золотисте сонячне тепло, легке віньєтування",
    "Airy pastels, cool mint highlights":
        "Повітряна пастель, прохолодні м’ятні світла",
    "Punchy greens, crisp everyday colour":
        "Виразні зелені, чіткий повсякденний колір",
    "Punchy greens, everyday street colour":
        "Виразні зелені, вуличний повсякденний колір",
    "Daylight cinema print, smooth roll-off":
        "Денна кіноплівка, плавні світла",
    "Tungsten cinema, cool shadows and halation":
        "Вольфрамова кіноплівка, прохолодні тіні й ореол",
    "Tungsten cinema, soft highlight bloom":
        "Вольфрамова кіноплівка, м’яке світіння світлих ділянок",
    "Deep blacks, bold landscape saturation":
        "Глибокі чорні, насичені пейзажні кольори",
    "Vivid slide colour, deep shadows":
        "Насичений слайдовий колір, глибокі тіні",
    "Crisp neutral slide, clean blues":
        "Чіткий нейтральний слайд, чисті сині",
    "Clean contrast, cool bright whites":
        "Чистий контраст, прохолодні яскраві білі",
    "Archival reds and yellows, dense contrast":
        "Архівні червоні й жовті, щільний контраст",
    "Cadmium reds, high-key cool flash scan":
        "Кадмієві червоні, прохолодний скан зі спалахом",
    "Green-teal film grade, lifted blacks":
        "Зелено-бірюзовий кіногрейд, підняті чорні",
    "Refined green-teal film grade":
        "Уточнений зелено-бірюзовий кіногрейд",
    "Amber and crimson reversed emulsion":
        "Бурштиново-багряна зворотна емульсія",
    "Richer amber-red reversed emulsion":
        "Насиченіша бурштиново-червона зворотна емульсія",
    "Turquoise skin, amber sky colour swap":
        "Бірюзова шкіра, бурштинове небо (заміна кольорів)",
    "Violet greens, mint sky colour swap":
        "Фіолетова зелень, м’ятне небо (заміна кольорів)",
    "False-colour crimson foliage":
        "Псевдокольорове багряне листя",
    "Soft paper grade, open shadows":
        "М’який фотопапір, відкриті тіні",
    "Classic 400 contrast and grain":
        "Класичний контраст і зерно ISO 400",
    "Pushed development, gritty contrast":
        "Пуш-проявлення, жорсткий зернистий контраст",
    "Hard paper, deep blacks and crisp whites":
        "Твердий папір, глибокі чорні й чіткі білі",
    "Cinema monochrome, silky midtones":
        "Чорно-біла кіноплівка, м’які півтони",
    "Soft cinema monochrome, open shadows":
        "М’яка чорно-біла кіноплівка, відкриті тіні",
    "Stock picker":
        "Вибір плівки",
    "Swipe the viewfinder":
        "Жест по видошукачу",
    "Swipe left or right across the viewfinder to step through the active mode's stocks or looks without opening the tray; the loaded stock name and note appear briefly over the frame.":
        "Проведіть ліворуч або праворуч по видошукачу, щоб перемикати плівки чи стилі поточного режиму без відкриття панелі; назва й короткий опис ненадовго з’являться поверх кадру.",
    "No photos yet":
        "Поки що немає фото",
    "Share":
        "Надіслати",
    "Share RAW":
        "Надіслати RAW",
    "Edit":
        "Редагувати",
    "Info":
        "Інфо",
    "Photos":
        "Фото",
    "Select":
        "Вибрати",
    "%s selected":
        "Вибрано: %s",
    "Showing photos from this session. Unlock to browse earlier shots.":
        "Показано фото цієї сесії. Розблокуйте телефон, щоб переглянути попередні кадри.",
    "Delete this item?":
        "Видалити цей файл?",
    "Delete %s items?":
        "Видалити файли (%s)?",
    "This removes the photo and its paired RAW file from the device.":
        "Це видалить фото та парний файл RAW із пристрою.",
    "This removes the file from the device.":
        "Це видалить файл із пристрою.",
    "File":
        "Файл",
    "Format":
        "Формат",
    "Dimensions":
        "Розміри",
    "Size":
        "Розмір",
    "Duration":
        "Тривалість",
    "Lens":
        "Об’єктив",
    "Location":
        "Місце",
    "Play":
        "Відтворити",
    "%s of every %s shots":
        "%s із кожних %s кадрів",
    "%s. Video saved to Photos › %s":
        "%s. Відео збережено у Фото › %s",
    "12 MP (Q85)":
        "12 Мп (Q85)",
    "3000 px (Q85)":
        "3000 пікс. (Q85)",
    "AE/WB LOCK (bottom left)":
        "AE/WB LOCK (внизу ліворуч)",
    "Active: %s":
        "Активно: %s",
    "Adds a black film rebate with shoot info along the top edge and the frame number below.":
        "Додає чорну плівкову облямівку з даними зйомки вздовж верхнього краю та номером кадру внизу.",
    "Adds a black film rebate with today's frame #, mode (FILM / LOOK / BW), shutter speed, aperture, EV, metering, and focal length.":
        "Додає чорну плівкову облямівку з сьогоднішнім номером кадру, режимом (FILM / LOOK / BW), витримкою, діафрагмою, EV, замірюванням і фокусною відстанню.",
    "Capture tier (Debug)":
        "Рівень запису (Debug)",
    "Choose %s in Settings › Wi-Fi":
        "Виберіть %s у Налаштування › Wi-Fi",
    "Choose either a film frame or a date stamp.":
        "Виберіть плівкову рамку або штамп дати.",
    "Close gallery":
        "Закрити галерею",
    "Collecting tuning data: %s more shots.":
        "Збір даних для налаштування: ще %s кадрів.",
    "Colour each photo's imprint from its main colour; Colour above is the fallback":
        "Колір відбитка на кожному фото береться з його головного кольору; колір вище — запасний",
    "Could not prepare the file for sharing.":
        "Не вдалося підготувати файл для надсилання.",
    "Could not save %s: %s":
        "Не вдалося зберегти %s: %s",
    "Could not save the video: %s":
        "Не вдалося зберегти відео: %s",
    "Delete tuning data":
        "Видалити дані налаштування",
    "Film stock":
        "Плівка",
    "Flash on":
        "Спалах увімкнено",
    "Gallery":
        "Галерея",
    "Grid view":
        "Сітка",
    "Imprints today's date in the bottom-right corner.":
        "Відбиває сьогоднішню дату в нижньому правому куті.",
    "Loading…":
        "Завантаження…",
    "Lock exposure and white balance":
        "Зафіксувати експозицію та баланс білого",
    "Mbit/s":
        "Мбіт/с",
    "Next photo: %s seconds, ISO %s":
        "Наступне фото: %s с, ISO %s",
    "No app opens it: copied":
        "Жоден застосунок не відкриває: скопійовано",
    "No location access: allow it for RawBoy Camera in the Settings app":
        "Немає доступу до геопозиції: дозвольте його для RawBoy Camera в застосунку «Налаштування»",
    "OK":
        "OK",
    "Opens your recent photos and videos inside the camera, with pinch-to-zoom, EXIF info, sharing, deletion and a grid view.":
        "Відкриває ваші останні фото й відео всередині камери: масштабування щипком, дані EXIF, надсилання, видалення та сітка.",
    "Password copied: choose %s in Settings › Wi-Fi":
        "Пароль скопійовано: виберіть %s у Налаштування › Wi-Fi",
    "Point the camera at one: a bar above the lenses shows what it holds. Tap it to open the link or copy the text (for Wi-Fi, the password); ✕ hides it. Settings › QR codes turns it off.":
        "Наведіть камеру на код: панель над об’єктивами покаже його вміст. Торкніться її, щоб відкрити посилання або скопіювати текст (для Wi-Fi — пароль); ✕ ховає її. У Налаштування › QR-коди це вимикається.",
    "Smudged lens":
        "Брудний об'єктив",
    "On iOS 26, the camera tells you when the phone thinks the lens is smudged: wipe it and the notice goes. It checks every few seconds, shows at most once in a while for each lens, and not while the phone is hot or in video mode. Settings › Smudged lens warning turns it off.":
        "В iOS 26 камера повідомляє, коли телефон вважає об'єктив забрудненим: протріть його, і повідомлення зникне. Перевірка йде кожні кілька секунд, для кожного об'єктива повідомлення з'являється не частіше, ніж раз на кілька хвилин, і не з'являється, поки телефон гарячий або ввімкнено відео. Вимкнути можна в Налаштування › Попередження про брудний об'єктив.",
    "ProRAW: cleaner in low light":
        "ProRAW: чистіше при слабкому світлі",
    "Pure RAW (off)":
        "Чистий RAW (вимк.)",
    "QR code: %s, %s":
        "QR-код: %s, %s",
    "RAW: single exposure":
        "RAW: один кадр",
    "Raw format":
        "Формат RAW",
    "Recording %s seconds":
        "Запис, %s с",
    "Recording stopped: no picture from the camera":
        "Запис зупинено: камера не дає зображення",
    "Settings › Cameras without RAW (off by default) also lists the cameras that give no RAW, often the ultra-wide or the selfie camera. They save the phone's own photo (HEIF in Display P3 where offered, else JPEG), developed with the look like a JPEG in Auto: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening baked in. Exposure is set in the camera (AE bias), so the phone keeps the highlights; the look's grain is halved. No DNG is kept for them.":
        "Налаштування › Камери без RAW (типово вимкнено) додає до списку камери, що не дають RAW, часто надширококутну або для селфі. Вони зберігають власне фото телефона (HEIF у Display P3, де доступно, інакше JPEG), оброблене стилем, як JPEG в Auto: нижча якість за RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. Експозиція задається в камері (зміщення AE), тож телефон зберігає світлі ділянки; зерно стилю зменшено вдвічі. DNG для них не зберігається.",
    "Shoot info (drag to reorder)":
        "Дані зйомки (перетягніть, щоб змінити порядок)",
    "Showing photos from this session. Allow Photos access in Settings for earlier shots.":
        "Показано фото цієї сесії. Дозвольте доступ до Фото в Налаштуваннях, щоб бачити попередні кадри.",
    "Shutter, volume buttons or Camera Control":
        "Затвор, кнопки гучності або Camera Control",
    "Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed JPEG. RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening already baked in. No DNG is kept for them.":
        "Деякі камери (часто надширококутна або для селфі) не дають RAW, лише оброблений телефоном JPEG. RawBoy проявляє цей JPEG: якість нижча за RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. DNG для них не зберігається.",
    "This iPhone: %s. Collect tuning data keeps a small copy of the viewfinder and of the photo for the next %s shots, with the camera's log and timings. Take a few ordinary scenes on each lens, two with a finger over the lens and two of a plain, evenly lit wall. Share tuning data sends them with a report on the phone's cameras as one file; it goes only where you send it.":
        "Цей iPhone: %s. «Зібрати дані для налаштування» зберігає невелику копію видошукача й фото для наступних %s кадрів разом із журналом і таймінгами камери. Зніміть кілька звичайних сцен на кожному об’єктиві, два кадри з пальцем на об’єктиві та два — рівно освітленої однотонної стіни. «Надіслати дані для налаштування» відправляє їх зі звітом про камери телефона одним файлом; він іде лише туди, куди ви його надішлете.",
    "Tuning":
        "Підлаштування під пристрій",
    "Turns the flash on or off.":
        "Вмикає або вимикає спалах.",
    "Unlock exposure and white balance":
        "Розблокувати експозицію та баланс білого",
    "Video saved to Photos › %s":
        "Відео збережено у Фото › %s",
    "About half a JPEG's size, 8-bit":
        "Приблизно вдвічі менше за JPEG, 8 біт",
    "Saved to Photos › RawBoy Camera RAW (with JPEG)":
        "Зберігається у Фото › RawBoy Camera RAW (з JPEG)",
    "RAW only, saved to Photos › RawBoy Camera RAW":
        "Лише RAW, зберігається у Фото › RawBoy Camera RAW",
    "Required on this iPhone":
        "Обов’язково на цьому iPhone",
    "Instant capture":
        "Миттєва зйомка",
    "Shoot again without waiting for the last photo":
        "Знімайте знову, не чекаючи на попереднє фото",
    "Adds a random film light leak to saved photos":
        "Додає випадкове засвічення плівки до збережених фото",
    "Also on the short edges; off keeps them on the long edges":
        "Також на коротких краях; вимкнено — лише на довгих",
    "Tap to open a link or copy the text or Wi-Fi password":
        "Торкніться, щоб відкрити посилання або скопіювати текст чи пароль Wi-Fi",
    "The camera's own: crops the picture a little, only in video mode":
        "Стабілізація самої камери: трохи обрізає кадр, лише у відеорежимі",
    "What the next photo will be shot at":
        "З якими параметрами буде знято наступне фото",
    "Still saving photos, wait a moment":
        "Фото ще зберігаються, зачекайте",
    "Not enough free space for another photo":
        "Недостатньо місця для ще одного фото",
    "Could not develop %s: %s. The RAW was saved instead.":
        "Не вдалося проявити %s: %s. Натомість збережено RAW.",
    "Could not keep %s: %s":
        "Не вдалося залишити %s: %s",
    "Could not save %s to Photos: %s. It is kept: tap Retry.":
        "Не вдалося зберегти %s у Фото: %s. Файл залишено на телефоні: торкніться «Повторити».",
    "Still can't save to Photos: %s":
        "Досі не вдається зберегти у Фото: %s",
    "Saved %s kept files to Photos":
        "Збережено у Фото файлів, що чекали: %s",
    "Recovered %s unsaved shots from last time":
        "Знайдено незбережених знімків з минулого разу: %s",
    "The phone is getting hot: the viewfinder is simplified":
        "Телефон нагрівається: видошукач спрощено",
    "The phone is very hot: photos are not developed until it cools down":
        "Телефон дуже гарячий: фото не проявляються, доки він не охолоне",
    "The phone is too hot: the camera is about to stop":
        "Телефон надто гарячий: камера ось-ось вимкнеться",
    "The phone has cooled down":
        "Телефон охолонув",
    "Recording stopped: the phone is too hot, the camera is about to stop":
        "Запис зупинено: телефон надто гарячий, камера ось-ось вимкнеться",
    "Recording stopped: the phone is too hot":
        "Запис зупинено: телефон надто гарячий",
    "The phone is too hot to record":
        "Телефон надто гарячий для запису",
    "Not enough free space to record":
        "Замало вільного місця для запису",
    "The battery is too low to record":
        "Заряд занадто низький для запису",
    "Storage is almost full: the recording will stop soon":
        "Пам'ять майже заповнена: запис невдовзі зупиниться",
    "The battery is low: the recording will stop soon":
        "Заряд низький: запис невдовзі зупиниться",
    "Recording stopped: not enough free space":
        "Запис зупинено: замало вільного місця",
    "Recording stopped: the battery is low":
        "Запис зупинено: низький заряд",
    "The phone is hot":
        "Телефон гарячий",
    "The phone is too hot: photos wait to be developed":
        "Телефон надто гарячий: фото чекають на проявку",
    "Recovered a video from last time":
        "Знайдено відео, яке не встигло зберегтись минулого разу",
    "%s unsaved · Retry":
        "Не збережено: %s · Повторити",
    "Saves the kept photos to Photos again":
        "Знову зберігає у Фото файли, що чекають",
    "Could not save the video: %s. It is kept: tap Retry.":
        "Не вдалося зберегти відео: %s. Файл залишено на телефоні: торкніться «Повторити».",
    "another app is using the camera":
        "камеру використовує інший застосунок",
    "the camera is not available with several apps on screen":
        "камера недоступна, коли на екрані кілька застосунків",
    "the phone is too hot":
        "телефон надто нагрівся",
    "the system took the camera":
        "систему перехопила камеру",
    "Camera paused: %s":
        "Камеру призупинено: %s",
    "Recording stopped: the camera stopped":
        "Запис зупинено: камера зупинилась",
    "The camera restarted":
        "Камеру перезапущено",
    "Camera error: %s":
        "Помилка камери: %s",
    "Manual controls (sliders button, right of the shutter)":
        "Ручне керування (кнопка з повзунками праворуч від затвора)",
    "Opens ISO, shutter speed, white balance (in kelvin) and EV over the bottom of the viewfinder; tap the button again to close. Tap a value to put its scale under them. Gray with a small A is automatic, yellow is held by you or locked. EV is exposure compensation, as on a camera in P mode: drag the scale (−3 to +3 in thirds of a stop), double-tap it or tap AUTO for 0. The lock button beside AUTO holds the exposure where it is (AE LOCK), as a press and hold does; tap it again to release it. Off 0, the exposure locks where it is (AE LOCK; white balance stays automatic), so pointing the camera elsewhere doesn't change it. The viewfinder shows the change at once; the photo is then shot brighter or darker (a longer exposure or a higher ISO for +, a lower ISO or a faster shutter for −). Drag the ISO or shutter scale to set the exposure by hand (photo mode): the other one stays where it was, both turn yellow, EV is off and MANUAL shows at the top; a darker or brighter picture stays that way. AUTO, a double tap or MANUAL releases both, and so do switching lenses, video, turning the flash on or leaving the app. Video has no ISO and shutter here; with the flash on, or on a lens without RAW, they only show. For white balance, drag its scale to set the colour temperature (2000 to 10000 K in steps of 100), or tap LOCK to hold it where it is (tap it again to let go); either shows WB LOCK at the top. AUTO releases it; switching lenses or leaving the app releases it too.":
        "Відкриває ISO, витримку, баланс білого (у кельвінах) та EV унизу видошукача; ще раз торкніться кнопки, щоб закрити. Торкніться значення, щоб під ними з’явилася його шкала. Сіре з маленькою A — автоматичне, жовте — задане вами або зафіксоване. EV — це експокорекція, як у камери в режимі P: тягніть шкалу (від −3 до +3 третинами ступеня), двічі торкніться її або натисніть АВТО, щоб повернути 0. Кнопка із замком біля АВТО фіксує експозицію там, де є (AE ФІКС.), як натиск і утримання; торкніться її ще раз, щоб зняти. Коли не 0, експозиція фіксується там, де є (AE ФІКС.; баланс білого лишається автоматичним), тож наведення камери деінде її не змінює. Видошукач одразу показує зміну, а фото знімається світлішим або темнішим (довша витримка чи вище ISO для +, нижче ISO чи коротша витримка для −). Тягніть шкалу ISO чи витримки, щоб задати експозицію вручну (у режимі фото): друге значення лишається яким було, обидва стають жовтими, EV вимикається, а вгорі з’являється РУЧНА; темніша чи світліша картинка такою й лишається. АВТО, подвійний дотик чи РУЧНА повертають обидва; так само зміна об’єктива, відео, увімкнення спалаху та вихід із застосунку. У відео ISO та витримки тут немає; зі спалахом або на об’єктиві без RAW вони лише показуються. Для балансу білого тягніть його шкалу, щоб задати колірну температуру (від 2000 до 10000 K кроком 100), або торкніться ФІКС., щоб утримати поточний (другий дотик знімає); в обох випадках угорі WB ФІКС. АВТО знімає; зміна об’єктива чи вихід із застосунку теж знімає.",
    "The film strip at the top of the stock tray. On (the default), the picker lists film stocks grouped by family (Colour negative, Cinema print, Slide), developed as the negative, its print and scan, with film grain and the red halation around bright lights; off, the looks on RawBoy's film LUTs. Each keeps its own pick. B&W uses only the black and white looks (with more contrast and grain while Film is on), and switching it off comes back to Film.":
        "Плівка вгорі панелі плівок. Увімкнено (типово): вибір показує плівки за групами (Кольоровий негатив, Кіноплівка, Слайд), проявлені як негатив, відбиток і скан, із зерном і червоним ореолом; вимкнено: стилі на плівкових LUT RawBoy. Кожен режим пам’ятає свій вибір. Ч/Б показує лише чорно-білі стилі (з більшим контрастом і зерном при ввімкненій «Плівці»), а вимкнення Ч/Б повертає до «Плівки».",
    "Tap the stock name under the picture, or the film button left of the shutter, to open a live stock tray along the bottom of the viewfinder: the Film and B&W toggles, family filters, the stocks with a short note each, and Warmth (Filter in B&W) under them. The frame stays visible while you preview.":
        "Торкніться назви плівки під кадром або кнопки з плівкою ліворуч від затвора, щоб відкрити панель плівок унизу видошукача: перемикачі «Плівка» та Ч/Б, фільтри груп, плівки з коротким описом, а під ними Теплота (у Ч/Б — Фільтр). Кадр залишається видимим під час перегляду.",
    "In the stock tray: warmer or cooler. Double-tap the slider or tap the arrow beside it to reset. How much of the look the photo gets (Strength) is in Settings.":
        "У панелі плівок: тепліше чи холодніше. Щоб скинути, двічі торкніться повзунка або натисніть стрілку біля нього. Скільки стилю отримає фото (Сила), налаштовується в Налаштуваннях.",
    "The controls move to the right, under your thumb: the shutter in the middle of the edge; beside it the film button with the stock name on top and the manual controls button below. The manual panel opens between them, the values in a column with an upright scale. RAW, Flash and Settings are at the left.":
        "Елементи керування переходять праворуч, під великий палець: затвор посередині краю; поруч угорі кнопка плівки з її назвою, унизу кнопка ручного керування. Ручна панель відкривається між ними: значення колонкою з вертикальною шкалою. RAW, Спалах і Налаштування зліва.",
    "The B&W button in the stock tray switches to black and white: the tray lists the black and white films, and Filter (Yellow, Orange, Red, Green) takes Warmth's place under the stocks. Like a coloured filter on the lens, it lightens its own colour and darkens the others: Red gives dark skies and smooth skin, Green darker skin and lighter leaves. The DNG stays in colour.":
        "Кнопка Ч/Б у панелі плівок перемикає на чорно-біле: панель показує чорно-білі плівки, а замість Теплоти під ними з’являється Фільтр (жовтий, оранжевий, червоний, зелений). Як кольоровий фільтр на об’єктиві, він висвітлює свій колір і затемнює інші: червоний дає темне небо й гладку шкіру, зелений — темнішу шкіру і світліше листя. DNG лишається кольоровим.",
    "At the top left: turns the flash on or off.":
        "Угорі ліворуч: вмикає або вимикає спалах.",
    "Help (this list, at the top), Save as HEIC (about half a JPEG's size), JPEG quality, Look strength, Smaller photos, Frames (Off by default, Date stamp in DD MM 'YY / 'YY MM DD / MM DD 'YY, or Pentax 645 film rebate with today's frame #, mode, shutter speed, aperture, EV, metering and focal length; both render in black and white in B&W mode), Geotag (saves where each photo was taken; asks for location access when turned on), Shutter sound (a click on each shot, off by default; always on where the law requires it), Grain (on by default), QR codes (on by default), Grid (a 3 x 3 grid over the viewfinder, off by default), Keep screen on (off by default; the phone doesn't lock while the camera is shown), Level (a line that lights up when the phone is straight, off by default), Histogram (live red, green and blue levels in a corner of the viewfinder), Remember camera & settings, Reset settings to defaults (keeps learned camera calibration), Collect tuning data (keeps a small copy of the viewfinder and of the photo for the next 10 shots, with the camera's log and timings; Share tuning data sends them with a report on the phone's cameras as one file, Delete removes them) and the licences. On an older iPhone whose graphics can't keep up, the viewfinder leaves out its colour noise reduction, then draws at a lower resolution, by itself; photos are unchanged.":
        "Довідка (цей список, угорі), зберігати як HEIC (приблизно вдвічі менше за JPEG), якість JPEG, Сила стилю, Менші фото, Рамки (типово вимкнено; штамп дати у форматі ДД ММ 'РР / 'РР ММ ДД / ММ ДД 'РР або плівкова облямівка Pentax 645 із сьогоднішнім номером кадру, режимом, витримкою, діафрагмою, EV, замірюванням і фокусною відстанню; у режимі B&W обидві чорно-білі), Геотег (зберігає, де зроблено кожне фото; просить доступ до геопозиції при вмиканні), Звук затвора (клацання на кожному кадрі, типово вимкнено; завжди ввімкнено там, де цього вимагає закон), Зерно (типово ввімкнено), QR-коди (типово ввімкнено), Сітка (сітка 3 × 3 над видошукачем, типово вимкнено), Не вимикати екран (типово вимкнено; телефон не блокується, поки камера на екрані), Рівень (лінія, що підсвічується, коли телефон рівний, типово вимкнено), Гістограма (червоні, зелені та сині рівні наживо в куті видошукача), Пам’ятати камеру та налаштування, Скинути налаштування (зберігає навчене калібрування камер), Зібрати дані для налаштування (зберігає невелику копію видошукача й фото для наступних 10 кадрів разом із журналом і таймінгами камери; Надіслати дані для налаштування відправляє їх зі звітом про камери телефона одним файлом, Видалити їх прибирає) і ліцензії. На старішому iPhone, чия графіка не встигає, видошукач сам прибирає шумозаглушення кольору, потім малює в нижчій роздільності; фото не змінюються.",
    "PHOTO and VIDEO under the shutter, or swipe sideways there (left for video). Switches to video: the shutter becomes a red record button (so do the volume buttons and Camera Control) and the picture is graded live with the look in 1080p at 24 or 30 fps (10-bit Apple Log on Pro iPhones, 10-bit HLG where offered, encoded as 10-bit HEVC with sound) into Photos › RawBoy Camera. EV in the manual controls locks the exposure as in photo mode and brightens or darkens the picture; LOCK under WB holds white balance and a tap on the picture locks focus, each on its own. The stock tray closes while recording. A phone held sideways records a landscape file; lens and camera can't change while recording and leaving the app stops it. Settings › Video picks Frame rate (24 or 30 fps), Video quality (Low, Optimal or High) and Video stabilization.":
        "ФОТО і ВІДЕО під затвором або проведіть там убік (ліворуч — відео). Перемикає на відео: затвор стає червоною кнопкою запису (так само кнопки гучності та Camera Control), а картинка записується зі стилем у 1080p з частотою 24 або 30 к/с (10-біт Apple Log на iPhone Pro, 10-біт HLG, де є, у 10-біт HEVC зі звуком) у Фото › RawBoy Camera. EV у ручному керуванні фіксує експозицію, як у фоторежимі, і робить картинку світлішою чи темнішою; ФІКС. під WB утримує баланс білого, а дотик до картинки фіксує фокус, кожне окремо. Під час запису панель плівок закривається. Телефон горизонтально записує горизонтальний файл; під час запису не можна змінити об’єктив і камеру, а вихід із застосунку зупиняє запис. Налаштування › Відео: частота кадрів (24 або 30 к/с), якість (низька, оптимальна, висока) та стабілізація.",
    "Manual controls":
        "Ручне керування",
    "SHUTTER":
        "ВИТРИМКА",
    "WB":
        "ББ",
    "Shutter speed":
        "Витримка",
    "White balance":
        "Баланс білого",
    "Set by hand":
        "Задано вручну",
    "Off while ISO and shutter are set by hand":
        "Вимкнено, поки ISO та витримку задано вручну",
    "MANUAL  ✕":
        "РУЧНА  ✕",
    "Automatic ISO and shutter speed":
        "Автоматичні ISO та витримка",
    "Locked":
        "Зафіксовано",
    "Automatic %s":
        "Авто: %s",
    "AUTO":
        "АВТО",
    "LOCK":
        "ФІКС.",
    "Help":
        "Довідка",
    "None":
        "Немає",
]
