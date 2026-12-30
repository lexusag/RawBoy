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
    "The phone has overheated: the camera is unavailable until it cools down. It will come back by itself":
        "Телефон перегрівся: камера недоступна, доки він не охолоне. Вона ввімкнеться сама",
    "Camera unavailable":
        "Камера недоступна",
    "Focus point":
        "Точка фокусування",
    "Track subject":
        "Стежити за об’єктом",
    "Not enough detail to track":
        "Замало деталей, щоб стежити",
    "TRACKING  ✕":
        "СТЕЖЕННЯ  ✕",
    "AF LOCK  ✕":
        "AF ФІКС.  ✕",
    "AE/AF LOCK  ✕":
        "AE/AF ФІКС.  ✕",
    "Unlock focus and exposure":
        "Розблокувати фокус та експозицію",
    "Swipe the picture up to make it brighter, down to make it darker.":
        "Проведіть по картинці вгору, щоб зробити світлішою, вниз — темнішою.",
    "With ISO and shutter set by hand, that swipe changes the shutter speed.":
        "Коли ISO й витримку задано вручну, цей жест змінює витримку.",
    "Active format: %s":
        "Формат запису: %s",
    "Selects it":
        "Вибирає",
    "This camera can't hold your white balance":
        "Ця камера не може тримати ваш баланс білого",
    "Your white balance is out of this camera's range: using the nearest":
        "Ваш баланс білого поза діапазоном цієї камери: взято найближчий",
    "Video holds the shutter at 1/%s or faster":
        "У відео витримка не довша за 1/%s",
    "ISO and shutter are automatic here; yours come back where they can be set":
        "Тут ISO та витримка автоматичні; ваші повернуться там, де їх можна задати",
    "Out of this camera's range: using %s":
        "Поза діапазоном цієї камери: взято %s",
    "Goes back to auto":
        "Повертає авто",
    "AE/WB LOCK":
        "AE/WB ФІКС.",
    "Locks the exposure where it is, without changing Exposure; white balance stays automatic. AE LOCK ✕ (bottom right) releases it.":
        "Фіксує експозицію такою, як є, не змінюючи повзунок; баланс білого лишається автоматичним. AE ФІКС. ✕ (праворуч унизу) знімає фіксацію.",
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
    "Hold the eye to see the picture without the look":
        "Утримуйте око, щоб побачити кадр без стилю",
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
    "Saves JPEG: larger than HEIC, opens everywhere":
        "Зберігає JPEG: більший за HEIC, відкривається всюди",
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
    "Photo shape":
        "Формат кадру",
    "Full":
        "Увесь",
    "Crops the saved JPEG; the viewfinder shades what is cut off. The DNG keeps the whole sensor":
        "Обрізає збережений JPEG; видошукач затіняє відрізане. DNG зберігає всю матрицю",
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
    "Show cameras without RAW":
        "Показувати камери без RAW",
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
    "Settings › Show cameras without RAW (off by default) also lists the cameras that give no RAW, often the ultra-wide or the selfie camera. They save the phone's own JPEG, developed with the look like a JPEG in Auto: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening baked in. Exposure is set in the camera, so the phone keeps the highlights; the look's grain is halved. No DNG is kept for them, and burst merging, depth and flash are off.":
        "Налаштування › Показувати камери без RAW (типово вимкнено) показує й камери, що не дають RAW, часто ширококутну або фронтальну. Вони зберігають власний JPEG телефона, проявлений зі стилем, як JPEG в Auto: якість нижча, ніж з RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. Експозиція задається в камері, тож телефон зберігає світла; зерно стилю вдвічі слабше. DNG для них не зберігається, а об’єднання серії, глибина й спалах вимкнені.",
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
    "Mirror front camera":
        "Віддзеркалювати фронтальну камеру",
    "Off: photos and videos from the front camera show the true image, text reads correctly. On: as the viewfinder shows them":
        "Вимкнено: фото й відео з фронтальної камери зберігаються без дзеркала, текст читається правильно. Увімкнено: як у видошукачі",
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
    "Double-tap tracking":
        "Стеження подвійним дотиком",
    "Double-tap a subject to follow it, again to let it go. A single tap only focuses":
        "Подвійний дотик на об'єкті вмикає стеження, ще один — вимикає. Одинарний лише фокусує",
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
    "Stabilization":
        "Стабілізація",
    "Turned on":
        "увімкнено",
    "Turned off":
        "вимкнено",
    "Stabilization: on":
        "Стабілізація: увімкнено",
    "Stabilization: off":
        "Стабілізація: вимкнено",
    "The round button at the viewfinder's edge turns stabilization on or off, not while recording.":
        "Кругла кнопка на краю видошукача вмикає й вимикає стабілізацію, але не під час запису.",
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
    "Tripod":
        "Штатив",
    "No dimming or sleep, until you leave the camera":
        "Без затемнення й сну, до виходу з камери",
    "Stay awake on the charger":
        "Не засинати на зарядці",
    "The camera doesn't sleep while charging":
        "Поки заряджається, камера не засинає",
    "Tap to continue":
        "Торкніться, щоб продовжити",
    "Left alone, the camera dims, then sleeps to save power. Touch to go on, or turn on Tripod in Settings.":
        "Коли камеру не чіпають, екран темніє, а потім вона засинає, щоб берегти заряд. Торкніться, щоб продовжити, або увімкніть «Штатив» у налаштуваннях.",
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
    "What the photo will be shot at, in a corner of the viewfinder (always shown in Street mode)":
        "З якими параметрами буде знято фото, у куті видошукача (у вуличному режимі показується завжди)",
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
    "Off: each start uses W, Yellow Portrait 400, default B&W stock and filter, no B&W, light leak or frame, default sliders":
        "Вимкнено: щоразу W, Yellow Portrait 400, типові Ч/Б-плівка й фільтр, без Ч/Б, засвічення й рамки, типові повзунки",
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
    "Shutter or volume buttons":
        "Затвор або кнопки гучності",
    "See the photo without the look.":
        "Побачити фото без стилю.",
    "UW · W · T":
        "UW · W · T",
    "Switch between the ultrawide, wide and telephoto lenses. The button next to the shutter switches to the selfie camera.":
        "Перемикання між надширококутним, широким і телеоб’єктивом. Кнопка біля затвора вмикає камеру для селфі.",
    "Zoom 1-10×":
        "Масштаб 1–10×",
    "For seeing something far away: pinch the viewfinder, or switch on Settings › Zoom buttons for + and − in the bottom right corner (hold to keep zooming). Tap the number between them to jump 1×, 2×, 5×, 10× and back to 1×. It zooms the viewfinder only: photos are still taken of the whole frame.":
        "Щоб роздивитися щось далеке: розведіть пальці на видошукачі або ввімкніть Налаштування › Кнопки масштабу, щоб у правому нижньому куті з’явилися + і − (утримуйте, щоб масштабувати далі). Торкніться числа між ними, щоб перейти на 1×, 2×, 5×, 10× і знову 1×. Масштабується лише видошукач: фото завжди робиться з усього кадру.",
    "Opens your recent photos and videos inside the camera, with pinch-to-zoom, EXIF info, sharing, deletion, a grid view and a button to open in Photos (over the lock screen, only shots from this session).":
        "Відкриває нещодавні фото та відео всередині камери: масштабування щипком, дані EXIF, надсилання, видалення, сітка та кнопка переходу в Галерею (на екрані блокування — лише кадри цієї сесії).",
    "Point the camera at one: a bar above the lenses shows what it holds. Tap it to open the link, join the Wi-Fi network or copy the text; ✕ hides it. Settings › QR codes turns it off.":
        "Наведіть камеру на код: смуга над кнопками об’єктивів покаже, що в ньому. Торкніться її, щоб відкрити посилання, підключитися до Wi-Fi або скопіювати текст; ✕ ховає її. Вимкнути можна в Налаштування › QR-коди.",
    "Look":
        "Стиль",
    "Look menu":
        "Меню стилів",
    "Exposure compensation, as on a camera in P mode: −3 to +3 EV in thirds of a stop. The camera still meters the scene, and the viewfinder shows the change at once; the photo is then shot brighter or darker (a longer exposure or a higher ISO for +, a lower ISO or a faster shutter for −), so a brighter photo has cleaner shadows and a darker one keeps more of the highlights. Warmth: warmer or cooler. Double-tap a slider to reset it. How much of the look the photo gets (Strength) is in Settings.":
        "Експокорекція, як у камери в режимі P: від −3 до +3 EV третинами ступеня. Камера й далі вимірює сцену, а видошукач одразу показує зміну; фото знімається світлішим або темнішим (довша витримка чи вище ISO для +, нижче ISO чи коротша витримка для −), тож світліше фото має чистіші тіні, а темніше зберігає більше світлих ділянок. Теплота: тепліше чи холодніше. Двічі торкніться повзунка, щоб скинути. Скільки стилю отримає фото (Сила), налаштовується в Налаштуваннях.",
    "The controls move to the right, under your thumb: the shutter in the middle of the edge, a tall slider beside it, and E and W (F, the filter, in B&W) to pick what the slider changes, with the lenses in a column beside them. Double-tap a letter or the slider to reset it. RAW, Frames, Portrait, Burst, Flash, ? and Settings are at the left.":
        "Елементи керування переходять праворуч, під великий палець: затвор посередині краю, поруч високий повзунок, а E і W (F, фільтр, у Ч/Б) обирають, що він змінює; кнопки об’єктивів стоять колонкою поряд. Двічі торкніться літери або повзунка, щоб скинути. RAW, Рамки, Портрет, Серія, Спалах, ? і Налаштування зліва.",
    "AE/WB LOCK (bottom right)":
        "AE/WB ФІКС. (внизу праворуч)",
    "Holds the current exposure and white balance in both photo and video modes, independently of focus lock. Tap AE/WB LOCK ✕ or switch lenses to release it.":
        "Утримує поточну експозицію та баланс білого у фото- і відеорежимі, незалежно від фіксації фокусу. Торкніться AE/WB ФІКС. ✕ або змініть об’єктив, щоб зняти.",
    "The PHOTO and VIDEO pill above the shutter, or swipe sideways on the shutter area (left for video). Switches to video: the shutter becomes a red record button and the picture is recorded with the look on it, 1080p (or 4K in Experimental) at 24 or 30 fps with stereo sound, into Movies/RawBoy Camera. Where supported, 10-bit HLG10 capture and 10-bit HEVC preserve wider dynamic range and cleaner gradients, and Exposure drives the camera's hardware AE directly without auto-exposure pumping. Lens and camera can't change while recording; leaving the app stops it. AE/WB LOCK (bottom right) holds the exposure and white balance and a tap on the picture locks focus, each on its own. Settings › Video quality picks Low, Optimal or High. Settings › Flat video for grading records Apple Log without the look, to grade later. Settings › Video stabilization chooses Standard (hardware optical + electronic), Optical (lens only, no crop) or Off. On long takes the screen dims and preview throttles if the phone warms up, and stops cleanly before overheating or filling storage. The first recordings on a phone may start a moment later while the camera finds a way to record on it; on some phones the viewfinder then restarts once and asks to press record again.":
        "Перемикач ФОТО і ВІДЕО над затвором або проведіть убік по області затвора (ліворуч — відео). Перемикає на відео: затвор стає червоною кнопкою запису, а картинка записується зі стилем, 1080p (або 4K в Експериментальному) з частотою 24 або 30 к/с зі стереозвуком, у Movies/RawBoy Camera. Де підтримується, захоплення 10-біт HLG10 і 10-біт HEVC зберігають ширший динамічний діапазон і плавніші градієнти, а Експозиція керує апаратною AE камери напряму без стрибків автоекспозиції. Під час запису не можна змінити об’єктив і камеру; вихід із застосунку зупиняє запис. AE/WB ФІКС. (внизу праворуч) утримує експозицію та баланс білого, а дотик до картинки фіксує фокус, кожне окремо. Налаштування › Якість відео: низька, оптимальна або висока. Налаштування › Пласке відео для кольорокорекції записує Apple Log без стилю, щоб обробити пізніше. Налаштування › Стабілізація відео обирає Стандартну (апаратна оптична + електронна), Оптичну (лише об’єктив, без обрізання) або Вимк. Під час довгих записів екран приглушується, а прев’ю зменшує частоту при нагріві, і запис акуратно зупиняється перед перегрівом чи заповненням пам’яті. Перші записи на телефоні можуть починатися із затримкою, поки камера шукає спосіб запису; на деяких телефонах видошукач один раз перезапускається і просить знову натиснути запис.",
    "RAW":
        "RAW",
    "Burst (stacked frames)":
        "Серія (складені кадри)",
    "Merge 8 frames into each shot without flash for less noise. Tap to cycle On, Auto (small A: merges in low light only; the default) and Off. Coloured when the next shot will merge, gray when it won't. Same as the Settings choice.":
        "Об’єднує 8 кадрів в один знімок без спалаху для меншого шуму. Торкніться, щоб перемикати: Увімк., Авто (мала A: об’єднує лише за слабкого світла; типово) і Вимк. Кольорова, коли наступний знімок об’єднуватиме, сіра, коли ні. Те саме, що вибір у Налаштуваннях.",
    "Turns Focus-flash on or off: the light comes on to help focusing, then the flash fires. On the selfie camera it lights the screen: a bright frame around the picture, with the screen at full brightness, for the moment of the shot.":
        "Вмикає або вимикає спалах із підсвіткою фокусу: світло вмикається, щоб допомогти навести фокус, потім спрацьовує спалах. На камері для селфі світиться екран: яскрава рамка навколо картинки з екраном на повну яскравість на мить знімка.",
    "Timer and long exposure (Experimental)":
        "Таймер і довга витримка (експериментально)",
    "Turn on Settings › Experimental features to get two more buttons beside the Photo / Video switch, under the picture. Timer: Off, 2, 5 or 10 s; the shutter counts down first so the phone can settle on a tripod, and pressing it again cancels. Long exposure: Off, 5, 10, 30 or 60 s of frames stacked into one photo, like an ND filter; the shutter stops it early. Settings picks Average (smooth water and clouds) or Lighten (light and star trails). Use a tripod; not used with flash or the full sensor resolution.":
        "Увімкніть Налаштування › Експериментальні функції, щоб з’явилися ще дві кнопки біля перемикача Фото / Відео під зображенням. Таймер: вимк., 2, 5 або 10 с; затвор спершу відлічує, щоб телефон заспокоївся на штативі, повторне натискання скасовує. Довга витримка: вимк., 5, 10, 30 або 60 с кадрів, складених в одне фото, як ND-фільтр; затвор зупиняє її раніше. У налаштуваннях можна вибрати «Усереднення» (гладка вода й хмари) або «Світліше» (сліди світла й зірок). Потрібен штатив; не працює зі спалахом і повною роздільністю сенсора.",
    "Save as HEIC (only on phones with a hardware HEIC encoder: about half a JPEG's size), JPEG quality, Look strength, Smaller photos, 50 MP / 48 MP (full sensor resolution on lenses that offer it; single frame, slower to save), Merge 8 frames (On, Auto or Off; each shot merges a burst of raws: less noise; hold still), Geotag (saves where each photo was taken; asks for location access when turned on), HDR gain map (Ultra HDR JPEGs: extra highlight range on HDR screens, off by default), Frames (Off by default, Date stamp in DD MM 'YY / 'YY MM DD / MM DD 'YY, or Pentax 645 film rebate with today's frame #, mode, shutter speed, aperture, EV, metering and focal length; both render in black and white in B&W mode), Grain (on by default), QR codes (on by default), Grid (a 3 x 3 grid over the viewfinder, off by default), Level (a line that turns yellow when the phone is straight, off by default), Histogram (live red, green and blue levels in a corner of the viewfinder), Remember camera & settings, Reset settings to defaults (keeps learned camera calibration), the phone profile (near the end: the chip and model detected and whether the camera has numbers tuned for it or the neutral profile for a phone nobody has tested), Share device report (a text file about this phone's cameras, GPU and video encoders for tuning the camera to it; it goes only where you send it), Collect tuning data (keeps a small copy of the viewfinder and of the photo for the next 10 shots, with the camera's log; Share tuning data sends them with the device report as one file, Delete removes them) and the licences.":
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
        "Відкрити",
    "Copy password":
        "Копіювати пароль",
    "Copy name":
        "Копіювати назву",
    "Email":
        "Написати",
    "Call":
        "Подзвонити",
    "Message":
        "SMS",
    "Map":
        "Карта",
    "Copy":
        "Копіювати",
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
    "%s Selected":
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
    "Password copied: choose %s in Settings › Wi-Fi":
        "Пароль скопійовано: виберіть %s у Налаштування › Wi-Fi",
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
    "Shoot info (drag to reorder)":
        "Дані зйомки (перетягніть, щоб змінити порядок)",
    "Showing photos from this session. Allow Photos access in Settings for earlier shots.":
        "Показано фото цієї сесії. Дозвольте доступ до Фото в Налаштуваннях, щоб бачити попередні кадри.",
    "Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed JPEG. RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening already baked in. No DNG is kept for them.":
        "Деякі камери (часто надширококутна або для селфі) не дають RAW, лише оброблений телефоном JPEG. RawBoy проявляє цей JPEG: якість нижча за RAW, менше запасу у світлах і тінях, а шумозаглушення й різкість телефона вже вбудовані. DNG для них не зберігається.",
    "This iPhone: %s. Collect tuning data keeps a small copy of the viewfinder and of the photo for the next %s shots, with the camera's log and timings. Take a few ordinary scenes on each lens, two with a finger over the lens and two of a plain, evenly lit wall. Share tuning data sends them with a report on the phone's cameras as one file; it goes only where you send it.":
        "Цей iPhone: %s. «Зібрати дані для налаштування» зберігає невелику копію видошукача й фото для наступних %s кадрів разом із журналом і таймінгами камери. Зніміть кілька звичайних сцен на кожному об’єктиві, два кадри з пальцем на об’єктиві та два — рівно освітленої однотонної стіни. «Надіслати дані для налаштування» відправляє їх зі звітом про камери телефона одним файлом; він іде лише туди, куди ви його надішлете.",
    "Tuning":
        "Підлаштування під пристрій",
    "Turns the flash on or off.":
        "Вмикає або вимикає спалах.",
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
        "камеру перехопила система",
    "Camera paused: %s":
        "Камеру призупинено: %s",
    "Recording stopped: the camera stopped":
        "Запис зупинено: камера зупинилась",
    "The camera restarted":
        "Камеру перезапущено",
    "Camera error: %s":
        "Помилка камери: %s",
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
    "Locked":
        "Зафіксовано",
    "Automatic %s":
        "Авто: %s",
    "AUTO":
        "АВТО",
    "Help":
        "Довідка",
    "None":
        "Немає",
    "Shooting, zoom, your pictures":
        "Зйомка, зум, перегляд",
    "Press the shutter or a volume button to take a photo.":
        "Зніміть фото великою кнопкою або кнопками гучності.",
    "Pinch, or tap a number such as 1 or 2, to zoom.":
        "Щоб змінити зум, зведіть чи розведіть пальці або торкніться числа, наприклад 1 чи 2.",
    "The camera button by the shutter switches to selfie.":
        "Кнопка з камерою біля затвора вмикає селфі.",
    "The small picture at the bottom opens your photos and videos.":
        "Мініатюра внизу відкриває ваші фото й відео.",
    "Focus and brightness":
        "Фокус і яскравість",
    "Tap and hold the picture":
        "Дотик і утримання на кадрі",
    "Tap the picture to lock focus there; brightness follows that spot.":
        "Торкніться кадру, щоб зафіксувати тут фокус; яскравість підлаштується під це місце.",
    "Double-tap a subject to track it. Tap TRACKING ✕ at the top to stop.":
        "Двічі торкніться об’єкта, щоб стежити за ним. Торкніться «СТЕЖЕННЯ ✕» угорі, щоб припинити.",
    "Press and hold the picture to lock focus and brightness there.":
        "Утримуйте палець на кадрі, щоб зафіксувати там фокус і яскравість.",
    "Tap AF LOCK ✕ or AE/AF LOCK ✕ at the top to unlock. Tap ✕ by the yellow values to go back to auto.":
        "Щоб зняти фіксацію, торкніться AF ФІКС. ✕ або AE/AF ФІКС. ✕ угорі. Щоб повернути авто, торкніться ✕ біля жовтих значень.",
    "EV, ISO, shutter, white balance":
        "EV, ISO, витримка, баланс білого",
    "Tap the values at the top, or the sliders button by the shutter, to set them yourself.":
        "Торкніться значень угорі або кнопки з повзунками біля затвора, щоб задати їх самому.",
    "EV makes the photo brighter (+) or darker (−).":
        "EV робить фото світлішим (+) або темнішим (−).",
    "You set the white values, the camera picks the gray ones marked A. The yellow one is on the dial.":
        "Білі значення задаєте ви, сірі з позначкою A вибирає камера. Жовте зараз на шкалі.",
    "AUTO, or a second tap on the chosen name, gives a value back to the camera.":
        "AUTO або повторний дотик до вибраної назви повертає значення камері.",
    "Your values stay when you change the lens, camera or photo and video.":
        "Ваші значення лишаються, коли ви міняєте об'єктив, камеру чи фото та відео.",
    "Film looks":
        "Плівки",
    "Pick a film, warmth, black and white":
        "Вибір плівки, теплота, чорно-біле",
    "Tap the film name, or swipe the picture sideways, to change it.":
        "Щоб змінити плівку, торкніться її назви або проведіть по кадру вбік.",
    "Warmth, in the film list, makes colours warmer or cooler.":
        "Теплота у списку плівок робить кольори теплішими чи холоднішими.",
    "The B&W button beside the shutter switches black and white on and off; the film list has it too.":
        "Кнопка Ч/Б біля затвора вмикає й вимикає чорно-білий режим; вона є і в списку плівок.",
    "Hold the eye button to see the picture without the film.":
        "Утримуйте кнопку з оком, щоб побачити кадр без плівки.",
    "Record with a film look":
        "Запис із плівкою",
    "Tap VIDEO by the shutter.":
        "Торкніться ВІДЕО біля затвора.",
    "The red button starts and stops recording.":
        "Червона кнопка починає й зупиняє запис.",
    "The video is recorded with the film you picked.":
        "Відео записується з обраною плівкою.",
    "Choose quality and frame rate in Settings.":
        "Якість і частоту кадрів обирайте в Налаштуваннях.",
    "RAW and flash":
        "RAW і спалах",
    "Photo format and light":
        "Формат фото і світло",
    "The flash button at the top left turns the flash on and off.":
        "Кнопка спалаху вгорі ліворуч вмикає та вимикає його.",
    "With RAW crossed out, the camera saves a finished photo.":
        "Коли RAW перекреслений, камера зберігає готове фото.",
    "With RAW on, it saves a DNG file for your own editing.":
        "З увімкненим RAW зберігається файл DNG для власної обробки.",
    "To get a finished photo too, turn on Also save JPEG in Settings.":
        "Щоб разом із DNG було й готове фото, увімкніть «Також зберігати JPEG» у Налаштуваннях.",
    "Version: %s":
        "Версія: %s",
    "Support me on Ko-fi":
        "Підтримати на Ko-fi",
    "Opens the manual controls":
        "Відкриває ручні налаштування",
    "Look strength, grain, effects":
        "Сила стилю, зерно, ефекти",
    "Frame rate, quality, stabilization":
        "Частота кадрів, якість, стабілізація",
    "Grid, level, histogram, zoom":
        "Сітка, рівень, гістограма, масштаб",
    "JPEG, HEIC, RAW, geotag":
        "JPEG, HEIC, RAW, геотег",
    "General":
        "Загальні",
    "Language, shutter sound, camera memory":
        "Мова, звук затвора, пам’ять камери",
    "About":
        "Про застосунок",
    "Film":
        "Плівка",
    "Shooting":
        "Зйомка",
    "On screen":
        "На екрані",
    "Controls":
        "Керування",
    // What tracking calls the thing it follows (SubjectPick.classNames).
    "Face":
        "Обличчя",
    "Person":
        "Людина",
    "Cat":
        "Кіт",
    "Dog":
        "Пес",
    "Figurine":
        "Фігурка",
    "Soft toy":
        "М’яка іграшка",
    "Doll":
        "Лялька",
    "Toy":
        "Іграшка",
    "Watch":
        "Наручний годинник",
    "Clock":
        "Годинник",
    "Cup":
        "Чашка",
    "Glass":
        "Склянка",
    "Bottle":
        "Пляшка",
    "Vase":
        "Ваза",
    "Flowers":
        "Квіти",
    "Flower":
        "Квітка",
    "Plant":
        "Рослина",
    "Chair":
        "Стілець",
    "Sofa":
        "Диван",
    "Lamp":
        "Лампа",
    "Candle":
        "Свічка",
    "Book":
        "Книжка",
    "Smartphone":
        "Телефон",
    "Laptop":
        "Ноутбук",
    "Keyboard":
        "Клавіатура",
    "TV":
        "Телевізор",
    "Monitor":
        "Монітор",
    "Headphones":
        "Навушники",
    "Sunglasses":
        "Сонцезахисні окуляри",
    "Glasses":
        "Окуляри",
    "Backpack":
        "Рюкзак",
    "Bag":
        "Сумка",
    "Shoe":
        "Взуття",
    "Ball":
        "М’яч",
    "Bicycle":
        "Велосипед",
    "Motorcycle":
        "Мотоцикл",
    "Car":
        "Машина",
    "Bird":
        "Птах",
    "Fruit":
        "Фрукт",
    "FX":
        "FX",
    "Film effects":
        "Ефекти плівки",
    "Light leak":
        "Засвічення плівки",
    "How often":
        "Як часто",
    "%s of %s":
        "%s з %s",
    "Sprockets on short sides too":
        "Перфорація і на коротких краях",
    "tap the selected frame to turn it off":
        "торкніться вибраної рамки, щоб вимкнути",
    "Light leak: off":
        "Засвічення плівки: вимкнено",
    "Light leak: every shot":
        "Засвічення плівки: кожен знімок",
    "Light leak: %s of %s shots":
        "Засвічення плівки: %s з %s знімків",
    "Extreme halation":
        "Екстремальна галація",
    "Extreme halation: on":
        "Екстремальна галація: увімкнено",
    "Extreme halation: off":
        "Екстремальна галація: вимкнено",
    "Strong red-orange glow around bright lights on the viewfinder and photos (white in B&W)":
        "Сильне червоно-помаранчеве світіння навколо яскравих джерел світла у видошукачі та на фото (біле у Ч/Б)",
    "Effects button on main screen":
        "Кнопка ефектів на головному екрані",
    "Light leak, halation and frame switch next to the shutter":
        "Засвічення плівки, галація й рамка поруч із затвором",
    "Light leak and frame switch next to the shutter":
        "Засвічення плівки й рамка поруч із затвором",
    "The FX button on the other side of the shutter sets the light leak and the film frame; tap the chosen frame again to turn it off.":
        "Кнопка FX з іншого боку від затвора задає засвічення плівки й плівкову рамку; торкніться вибраної рамки ще раз, щоб вимкнути.",
    "Effects":
        "Ефекти",
    "Highlight protection":
        "Захист світлих тонів",
    "Off while flash is on":
        "Вимкнено, коли спалах увімкнено",
    "RAW lenses only":
        "Лише об’єктиви з RAW",
    "Turns it off":
        "Вимикає",
    "Turn off %s":
        "Вимкнути: %s",
    "DR (+1 or +2) underexposes the raw to protect bright highlights, then lifts the picture back to normal brightness.":
        "DR (+1 або +2) недоекспонує raw, щоб зберегти яскраві світлі тони, а потім повертає нормальну яскравість кадру.",
    "DR Auto picks Off, +1 or +2 for you, only when bright areas are about to clip.":
        "DR Авто сам вибирає Вимк., +1 або +2, лише коли яскраві ділянки ось-ось пересвітяться.",
    "DR curve":
        "Крива DR",
    "DR Auto picks Off, +1 or +2 for you, only when bright areas are about to clip. Curve: softer highlights and shadows kept down for DR +1 and +2":
        "DR Авто сам вибирає Вимк., +1 або +2, лише коли яскраві ділянки ось-ось пересвітяться. Крива: м’якші світлі тони й не підняті тіні для DR +1 і +2",
    "Local tone (Experimental)":
        "Локальне тонування (експеримент)",
    "Opens dark regions of wide scenes on DR shots. Skipped when the phone is hot":
        "Відкриває темні ділянки широких сцен на кадрах з DR. Пропускається, коли телефон гарячий",
    "Double tap to switch DR off or on. Hold for more choices":
        "Двічі торкніться, щоб вимкнути або ввімкнути DR. Утримуйте для інших варіантів",
    "Auto, now %s":
        "Авто, зараз %s",
    "Burst merge":
        "Об’єднання серії",
    "Uses the selected RAW format for every shot":
        "Використовує обраний формат RAW для кожного кадру",
    "Merges 4 Bayer RAW frames in dim light and up to Burst frames in the dark; uses your RAW format in good light":
        "Об’єднує 4 кадри Bayer RAW при слабкому світлі й до «Кадри в серії» в темряві; у хорошому світлі використовує обраний RAW",
    "Always merges Bayer RAW frames for cleaner shadows (flash off)":
        "Завжди об’єднує кадри Bayer RAW для чистіших тіней (без спалаху)",
    "Burst frames":
        "Кадри в серії",
    "%s frames":
        "%s кадрів",
    "Highlight bracket (Experimental)":
        "Брекетинг світлих тонів (експериментально)",
    "Adds two −2 EV frames to recover bright highlights":
        "Додає два кадри −2 EV для відновлення яскравих світлих тонів",
    "Handheld":
        "З рук",
    "Handheld: rest the phone on something for a sharper picture":
        "З рук: обіприть телефон на щось, щоб знімок був чіткішим",
    "Opens presets and durations":
        "Відкриває сцени й тривалість",
    "Braced":
        "З опорою",
    "Hold still: merging %s":
        "Не рухайтеся: об’єднуємо %s",
    "merges %s":
        "об’єднує %s",
    "Night merges %s":
        "«Ніч» об’єднує %s",
    "no Bayer RAW on this lens":
        "цей об’єктив не має Bayer RAW",
    "not with flash":
        "не зі спалахом",
    "enough light, one frame":
        "світла досить, один кадр",
    "Capturing %s frames":
        "Зйомка %s кадрів",
    "Capturing %s of %s frames":
        "Зйомка %s з %s кадрів",
    "Stopping… %s":
        "Зупинка… %s",
    "The layers beside the flash are Burst merge: tap for On, Auto (by the light) or Off. When the next photo merges frames, the shutter is amber; hold still until its countdown ends. A red number counts photos not saved yet: press and hold to try again.":
        "Шари біля спалаху — це об’єднання серії: торкніться, щоб вибрати «Увімк.», «Авто» (за світлом) або «Вимк.». Коли наступне фото об’єднає кадри, затвор бурштиновий; не рухайтеся, доки не скінчиться відлік на ньому. Червоне число — ще не збережені фото: натисніть і потримайте, щоб спробувати знову.",
    "Merging…":
        "Об’єднання…",
    "Merging frames":
        "Об’єднання кадрів",
    "Stop capture":
        "Зупинити зйомку",
    "%s of %s frames":
        "%s з %s кадрів",
    "Stopping capture, keeping %s frames":
        "Зупинка зйомки, зберігається %s кадрів",
    "Capture stopped: the phone is too hot":
        "Зйомку зупинено: телефон занадто гарячий",
    "Saved %s of %s frames":
        "Збережено %s з %s кадрів",
    "Highlight bracket (Experimental) adds two −2 EV frames to recover bright highlights.":
        "«Брекетинг світлих тонів (експериментально)» додає два кадри −2 EV для відновлення яскравих світлих тонів.",
    "LONG":
        "ДОВГА",
    "Long":
        "Довга витримка",
    "Water":
        "Вода",
    "Sky":
        "Небо",
    "Remove people":
        "Прибрати людей",
    "People":
        "Люди",
    "Night steady":
        "Ніч зі штатива",
    "Night hint":
        "Підказка «Ніч»",
    "Offers Night in the dark. It never turns itself on":
        "Пропонує «Ніч» у темряві. Сама ніколи не вмикається",
    "Opens the Night choices":
        "Відкриває вибір режиму «Ніч»",
    "Night: shooting Bayer RAW 12 MP":
        "Ніч: знімає в Bayer RAW 12 МП",
    "Dark: prop the phone":
        "Темно: обіприть телефон",
    "Tripod: %s long frames":
        "Штатив: %s довгих кадрів",
    "Night saved · %s frames merged":
        "Ніч збережено · злито %s кадрів",
    "Night":
        "Ніч",
    "Night trails":
        "Світлові сліди",
    "Trails":
        "Сліди",
    "%s, up to %s":
        "%s, до %s",
    "Long exposure requires a RAW lens":
        "Довга витримка потребує об’єктива з RAW",
    "Starting %s long exposure":
        "Початок довгої витримки: %s",
    "Smooth water, clouds, crowds, night":
        "Плавна вода, хмари, без людей, ніч",
    "Tap the shutter again at any time to stop early and save all frames captured so far.":
        "Торкніться затвора ще раз у будь-який момент, щоб зупинити раніше та зберегти вже зняті кадри.",
    "Saved single frame (could not stack)":
        "Збережено один кадр (не вдалося скласти)",
    "Smooth":
        "Плавний",
    "Hybrid":
        "Гібрид",
    "Discard":
        "Не зберігати",
    "Discard this exposure?":
        "Не зберігати цей знімок?",
    "It isn't saved yet and can't be brought back.":
        "Його ще не збережено. Повернути його не вийде.",
    "Timelapses are only in RawBoy and are not in the iPhone backup.":
        "Таймлапси є лише в RawBoy і не входять у резервну копію iPhone.",
    "Save":
        "Зберегти",
    "no frames captured":
        "не знято жодного кадру",
    "Sharp subject":
        "Різкий об’єкт",
    "No person found to keep sharp":
        "Людину для різкості не знайдено",
    "Finding the person…":
        "Шукаємо людину…",
    "In Water and Night trails, track a person before you press the shutter: Sharp subject keeps their face and still parts crisp, with their motion trail around them.":
        "У режимах «Вода» та «Світлові сліди» увімкніть стеження за людиною перед натисканням затвора: «Різкий об’єкт» залишить обличчя й нерухоме чіткими, а навколо буде слід руху.",
    "Sharp subject works in Water and Trails":
        "Різкий об’єкт працює в режимах «Вода» та «Сліди»",
    "Tap LONG by the shutter for long exposures: Water and Night trails run live at 30 fps and save a 16-bit Linear DNG; Sky, Remove people, and Night steady stack 12 MP Bayer RAW frames.":
        "Торкніться ДОВГА біля затвора для довгих витримок: «Вода» й «Світлові сліди» працюють наживо при 30 к/с і зберігають 16-бітний Linear DNG; «Небо», «Прибрати людей» і «Ніч зі штатива» складають 12-МП кадри Bayer RAW.",
    "For Water and Night trails, pick Smooth, Trails, or Hybrid right after capture before saving.":
        "Для «Води» й «Світлових слідів» оберіть «Плавний», «Сліди» або «Гібрид» одразу після зйомки перед збереженням.",
    "Choose a duration from 3 s to 30 s, turn on −2 EV on RAW presets for bright lamps or sky highlights, and brace the phone or use a tripod.":
        "Оберіть тривалість від 3 до 30 с, увімкніть −2 EV на RAW-режимах для захисту яскравих ламп чи неба та зафіксуйте телефон або скористайтеся штативом.",
    "How to use":
        "Як користуватися",
    "How strongly the film look is applied":
        "Наскільки сильно діє плівка",
    "How often a leak is added":
        "Як часто додається засвічення",
    "A film frame around saved photos":
        "Плівкова рамка навколо збережених фото",
    "24 looks like film, 30 is smoother":
        "24 схоже на кіно, 30 плавніше",
    "Higher quality makes a bigger file":
        "Вища якість — більший файл",
    "Thirds lines over the picture":
        "Лінії третин поверх картинки",
    "A line that shows when the phone is level":
        "Лінія, що показує, коли телефон рівно",
    "Dark to bright tones as a graph; the right edge is the highlights":
        "Тони від темних до світлих у вигляді графіка; правий край — світлі тони",
    "Pinch zooms through all lenses, or only switches between them":
        "Щипок змінює зум крізь усі об'єктиви або лише перемикає їх",
    "Higher: a better picture and a bigger file":
        "Вище — краща картинка й більший файл",
    "Which raw the camera records; fixed while recording or merging":
        "Який RAW записує камера; не змінюється під час запису чи злиття",
    "More frames: cleaner shadows, a longer wait":
        "Більше кадрів — чистіші тіні, довше чекати",
    "The picture inside the DNG that Photos and Files show":
        "Картинка всередині DNG, яку показують Фото й Файли",
    "Follows the phone unless you pick a language":
        "Як на телефоні, доки ви не оберете мову",
    "Take photos with the shutter or a volume button. Pinch, or tap 1 or 2, to zoom.":
        "Знімайте затвором або кнопкою гучності. Щипок або 1 / 2 — зум.",
    "Tap the picture to focus; press and hold to lock focus and brightness. Double-tap a subject to follow it, again to let it go. Swipe up or down for brighter or darker.":
        "Дотик по кадру — фокус; утримання фіксує фокус і яскравість. Подвійний дотик на об'єкті — стежити, ще один — відпустити. Свайп угору чи вниз — світліше чи темніше.",
    "Tap the film name, or swipe the picture sideways, to change the film. B&W and FX are beside the shutter.":
        "Назва плівки або свайп убік — інша плівка. Ч/Б і FX — біля затвора.",
    "VIDEO and LONG are beside the shutter too. Tap the values at the top to set EV, ISO, shutter and white balance by hand.":
        "ВІДЕО і ДОВГА теж біля затвора. Торкніться значень угорі, щоб задати EV, ISO, витримку і баланс білого вручну.",
    "Everything else is explained under its own row in Settings.":
        "Усе інше пояснено в Налаштуваннях під відповідним рядком.",
    "Could not keep the timelapse. The recording is kept: it is saved to Photos at the next start.":
        "Не вдалося зберегти таймлапс. Запис не втрачено: при наступному запуску його буде збережено у «Фото».",
    "%s. Timelapse kept in the gallery":
        "%s. Таймлапс збережено в галереї",
    "Timelapse":
        "Таймлапс",
    "Export failed: %s":
        "Не вдалося експортувати: %s",
    "Frame rate":
        "Частота кадрів",
    "about %s":
        "приблизно %s",
    "Timelapse preview":
        "Перегляд таймлапсу",
    "Boomerang":
        "Бумеранг",
    "Stabilize":
        "Стабіл.",
    "Blur":
        "Розмиття",
    "Light":
        "Легка",
    "Strong":
        "Сильна",
    "Strength":
        "Сила",
    "Motion blur":
        "Розмиття руху",
    "Sample picture":
        "Приклад кадру",
    "The preview is rendered the way the export will be. A sample picture shows meanwhile.":
        "Перегляд рендериться так само, як експорт. Поки він готується, видно приклад кадру.",
    "Preparing the preview %s%%":
        "Готую перегляд %s%%",
    "Smooths the camera's shake and crops the edges a little.":
        "Згладжує тремтіння камери й трохи обрізає краї.",
    "Blends the pictures between two shown ones. The preview is rendered the way the export will be.":
        "Змішує кадри між двома показаними. Перегляд рендериться так само, як експорт.",
    "Motion blur needs a speed of 4× or more.":
        "Розмиття руху потребує швидкості 4× або більше.",
    "about %s min to render":
        "приблизно %s хв обробки",
    "The original stays in RawBoy until you export it. Deleting the app deletes it.":
        "Оригінал залишається в RawBoy, доки ви його не експортуєте. Якщо видалити застосунок, він зникне.",
    "TIMELAPSE":
        "ТАЙМЛАПС",
    "%s frames · %s fps":
        "%s кадрів · %s к/с",
    "Speed %s times":
        "Швидкість у %s рази",
    "Loop":
        "Петля",
    "Export":
        "Експорт",
    "Crop":
        "Обрізати",
    "Making the GIF…":
        "Створюємо GIF…",
    "Rendering the video…":
        "Монтуємо відео…",
    "Trim start":
        "Початок фрагмента",
    "Trim end":
        "Кінець фрагмента",
    "Save the video to Photos":
        "Зберегти відео у «Фото»",
    "fps":
        "к/с",
    "A GIF holds at most 30 seconds: the rest is cut.":
        "GIF вміщує щонайбільше 30 секунд: решту буде обрізано.",
    "The video file":
        "Файл відео",
    "Original to Files":
        "Оригінал у «Файли»",
    "Photos gets only the finished video. The original stays in RawBoy.":
        "«Фото» отримують лише готове відео. Оригінал залишається в RawBoy.",
    "No timelapses yet":
        "Таймлапсів ще немає",
    "Delete this timelapse?":
        "Видалити цей таймлапс?",
    "The original recording is deleted with it.":
        "Разом із ним буде видалено оригінальний запис.",
    "It was never exported: the original recording is lost.":
        "Його не експортували: оригінальний запис буде втрачено.",
    "%s frames · %s":
        "%s кадрів · %s",
    "%ss":
        "%sс",
    "%s free":
        "%s вільно",
    "%s left":
        "ще %s",
    "up to 5 min, no sound":
        "до 5 хв, без звуку",
    "room for %s":
        "місця на %s",
    "about %s of video":
        "близько %s відео",
    "%s h %s min":
        "%s год %s хв",
    "%s min":
        "%s хв",
    "Mix":
        "Змішати",
    "Lighten":
        "Світліше",
    "Screen":
        "Екран",
    "Darken":
        "Темніше",
    "Blends both shots evenly":
        "Рівномірно змішує обидва кадри",
    "Keeps the brighter pixel":
        "Залишає світліший піксель",
    "Brightens softly, no blown highlights":
        "М’яко висвітлює без засвітів",
    "Keeps the darker pixel":
        "Залишає темніший піксель",
    "Double exposure":
        "Подвійна експозиція",
    "%s, first shot taken":
        "%s, перший кадр знято",
    "Discard the first shot":
        "Скасувати перший кадр",
    "Double exposure needs a lens with RAW":
        "Подвійній експозиції потрібен об’єктив із RAW",
    "First shot taken: frame the second":
        "Перший кадр знято: скомпонуйте другий",
    "Opens the film effects":
        "Відкриває ефекти плівки",
    "Double exposure (Mix, Lighten, Screen or Darken) lays PHOTO's next two shots in one photo: the first is blended into the picture as the photo will be while you frame the second, with any lens. Hold the chip to pick a blend; ✕ starts over.":
        "Подвійна експозиція (Змішати, Світліше, Екран або Темніше) накладає два наступні кадри ФОТО в одне фото: перший накладається на зображення так, як буде на фото, поки ви компонуєте другий, будь-яким об’єктивом. Утримуйте кнопку, щоб вибрати режим; ✕ починає спочатку.",
    "Couldn't open the photo":
        "Не вдалося відкрити фото",
    "Couldn't save the edits. Free up some space on the phone.":
        "Не вдалося зберегти зміни. Звільніть місце на телефоні.",
    "Revert to original?":
        "Повернути оригінал?",
    "Revert to original":
        "Повернути оригінал",
    "Revert":
        "Повернути",
    "The photo goes back to how it was shot, with the look chosen in the camera. You can undo this.":
        "Фото стане таким, як було знято, зі стилем, вибраним у камері. Це можна скасувати.",
    "The photo goes back to how it was shot, with the look chosen in the camera.":
        "Фото стане таким, як було знято, зі стилем, вибраним у камері.",
    "Undo":
        "Скасувати",
    "Redo":
        "Повторити",
    "More":
        "Більше",
    "Hold to see it as shot":
        "Утримуйте, щоб побачити, як знято",
    "As shot":
        "Як знято",
    "Your edits are here":
        "Ваші зміни на місці",
    "Allow Photos access in Settings to edit photos.":
        "Дозвольте доступ до Фото в Параметрах, щоб редагувати знімки.",
    "Back to the original":
        "Оригінал повернено",
    "Edited":
        "Змінено",
    "Contrast":
        "Контраст",
    "Highlights":
        "Світлі",
    "Shadows":
        "Тіні",
    "Whites":
        "Білі",
    "Blacks":
        "Чорні",
    "Detail":
        "Деталі",
    "Retouch":
        "Ретуш",
    "Basic":
        "Основне",
    "Levels":
        "Рівні",
    "Curve":
        "Крива",
    "Levels & Curve":
        "Рівні й крива",
    "Black":
        "Чорне",
    "White":
        "Біле",
    "Out black":
        "Вих. чорне",
    "Out white":
        "Вих. біле",
    "Input":
        "Вхід",
    "Output":
        "Вихід",
    "Blue":
        "Синій",
    "Add point":
        "Додати точку",
    "Remove point":
        "Прибрати точку",
    "Auto levels":
        "Автоматичні рівні",
    "Magenta":
        "Пурпурний",
    "Green to magenta":
        "Від зеленого до пурпурного",
    "Blue to yellow":
        "Від синього до жовтого",
    "Grey can shift now":
        "Тепер сіре може змінити колір",
    "Lock grey":
        "Закріпити сіре",
    "Unlock grey":
        "Відкріпити сіре",
    "Magnification":
        "Збільшення",
    "Edited in a newer version of the app. Some of the changes don't show here":
        "Змінено в новішій версії програми. Частину змін тут не видно",
    "This photo's %s has edits too. They show after Revert to original":
        "У %s цього фото теж є правки. Їх буде видно після «Повернути оригінал»",
    "%s is back to the original. The edits of %s show now":
        "%s повернуто до оригіналу. Тепер видно правки %s",
    "Pick a tone in the photo":
        "Вибрати тон на фото",
    "Point %s of %s":
        "Точка %s з %s",
    "There is nothing to stretch here":
        "Тут немає що розтягувати",
    "The levels already fill the range":
        "Рівні вже заповнюють увесь діапазон",
    "AUTO works with RAW photos":
        "АВТО працює з фото RAW",
    "All Photos":
        "Усі фото",
    "Full size":
        "Повний розмір",
    "RAW + edits":
        "RAW + зміни",
    "1 photo":
        "1 фото",
    "%s photos":
        "%s фото",
    "1 video":
        "1 відео",
    "%s videos":
        "%s відео",
    "%s for %s photos":
        "%s за %s фото",
    "Each photo is exported with its own edits.":
        "Кожне фото експортується зі своїми змінами.",
    "Edits stay in RawBoy. The original is not changed.":
        "Зміни лишаються в RawBoy. Оригінал не змінюється.",
    "The RAW files with your edits beside them, for RawBoy on a computer.":
        "Файли RAW і ваші зміни поруч із ними, для RawBoy на комп’ютері.",
    "Left out, without a RAW of their own: %s.":
        "Без власного RAW, не ввійдуть: %s.",
    "Videos are left out.":
        "Відео не ввійдуть.",
    "Videos go along only with Share.":
        "Відео додаються лише через «Поділитися».",
    "Save to Files":
        "Зберегти у Файли",
    "Save to Photos":
        "Зберегти у Фото",
    "Saved to Files":
        "Збережено у Файли",
    "Exporting %s of %s":
        "Експорт %s із %s",
    "Exporting…":
        "Експорт…",
    "to Photos":
        "у Фото",
    "Photos already exported stay.":
        "Уже експортовані фото залишаться.",
    "Not enough space on the phone for the files.":
        "На телефоні не вистачає місця для файлів.",
    "Select Kept (%s)":
        "Вибрати залишені (%s)",
    "Delete Rejected (%s)":
        "Видалити відхилені (%s)",
    "Delete the Rejected Photo?":
        "Видалити відхилене фото?",
    "Delete %s Rejected Photos?":
        "Видалити відхилені фото: %s?",
    "Include location":
        "Додати місце зйомки",
    "File size":
        "Розмір файлу",
    "Quality":
        "Якість",
    "Lossless":
        "Без втрат",
    "Large":
        "Великий",
    "Medium":
        "Середній",
    "Small":
        "Малий",
    "Calculating…":
        "Обчислення…",
    "Paused":
        "Призупинено",
    "Stop":
        "Зупинити",
    "no location":
        "без місця",
    "Already in Photos":
        "Уже є у Фото",
    "Saved to Photos":
        "Збережено у Фото",
    "Saved to Photos: %s":
        "Збережено у Фото: %s",
    "Not enough space on the phone to save the copy.":
        "На телефоні замало місця, щоб зберегти копію.",
    "Allow Photos access in Settings to save copies.":
        "Дозвольте доступ до Фото в Налаштуваннях, щоб зберігати копії.",
    "Not saved: %s of %s.":
        "Не збережено: %s із %s.",
    "The location can't be taken out of this file. Turn on Include location to share it.":
        "Місце зйомки не можна прибрати з цього файлу. Щоб поділитися, увімкніть «Додати місце зйомки».",
    "Couldn't save the copy to Photos.":
        "Не вдалося зберегти копію у «Фото».",
    "Open Photos":
        "Відкрити «Фото»",
    "Tint":
        "Відтінок",
    "Saturation":
        "Насиченість",
    "Copy edits":
        "Копіювати правки",
    "Copy parts":
        "Що копіювати",
    "Copy selected":
        "Копіювати вибране",
    "Paste edits":
        "Вставити правки",
    "Edits copied":
        "Правки скопійовано",
    "Edits pasted":
        "Правки вставлено",
    "The photo already has these edits":
        "На фото вже є ці правки",
    "The white balance of a JPEG stays as the camera set it":
        "Баланс білого в JPEG лишається таким, як у камері",
    "Pasted without the white balance: a JPEG keeps its own":
        "Вставлено без балансу білого: у JPEG він свій",
    "Pasted to %s photos":
        "Вставлено на %s фото",
    "White balance skipped on %s JPEG":
        "Баланс білого пропущено на %s JPEG",
    "Not opened: %s":
        "Не відкрилось: %s",
    "Couldn't open: %s. Originals in iCloud need a connection.":
        "Не вдалося відкрити: %s. Для оригіналів з iCloud потрібен інтернет.",
    "Pasting %s of %s":
        "Вставлення %s з %s",
    "Undo paste":
        "Скасувати вставку",
    "No connection. The original is in iCloud.":
        "Немає інтернету. Оригінал в iCloud.",
    "Downloading from iCloud":
        "Завантаження з iCloud",
    "%s of the original":
        "%s оригіналу",
    "No connection":
        "Немає інтернету",
    "The original is in iCloud. Connect to the internet to edit it.":
        "Оригінал в iCloud. Підключіться до інтернету, щоб редагувати.",
    "Photo was deleted":
        "Фото видалено",
    "It is no longer in Photos. Your edits are kept.":
        "Його вже немає у Фото. Правки збережено.",
    "Next photo":
        "Наступне фото",
    "Try again":
        "Спробувати ще",
    "Opening %s":
        "Відкриття %s",
    "Photo %s of %s":
        "Фото %s з %s",
    // The photo editor's rows, panels and local edits.
    "Already in this JPEG":
        "Уже є в цьому JPEG",
    "Another":
        "Інший",
    "Another light leak":
        "Інший засвіт",
    "In photo":
        "На фото",
    "The camera's settings choose how it looks":
        "Вигляд задають налаштування камери",
    "A film frame or the date":
        "Рамка плівки або дата",
    "The date of this photo isn't known":
        "Дата цього фото невідома",
    "Film frame":
        "Рамка плівки",
    "Auto light and color":
        "Автоматичні світло й колір",
    "More adjustments":
        "Інші налаштування",
    "More light":
        "Ще світло",
    "Pick":
        "Вибрати",
    "Adjust":
        "Правки",
    "Faces are found again on each photo. On a JPEG, the white balance is skipped: the camera has already applied it.":
        "Обличчя шукаються на кожному фото заново. Для JPEG баланс білого пропускається: камера його вже застосувала.",
    "A photo can have %s local edits":
        "На фото може бути %s локальних правок",
    "Local edits":
        "Локальні правки",
    "What to change?":
        "Що змінити?",
    "Add a local edit":
        "Додати локальну правку",
    "No local edits yet":
        "Локальних правок ще немає",
    "Tap + to change only a part of the photo: the sky, a face, a spot.":
        "Торкніться +, щоб змінити лише частину фото: небо, обличчя, пляму.",
    "Rename local edit":
        "Перейменувати правку",
    "Match exposure":
        "Вирівняти експозицію",
    "Move local edits":
        "Перемістити правки",
    "Light and color over the finished look":
        "Світло й колір поверх готового стилю",
    "Light and color are already automatic":
        "Світло й колір уже автоматичні",
    "Local edit copied":
        "Локальну правку скопійовано",
    "Pasted from photo %s":
        "Вставлено з фото %s",
    "Exposure matched to it: %s":
        "Експозицію вирівняно за ним: %s",
    "Are they off the face? Move them all at once.":
        "Не на обличчі? Перемістіть усі разом.",
    "Back to the whole photo":
        "Назад до всього фото",
    "Change only a part":
        "Змінити лише частину",
    "The sky, a face, a spot: this button adds a local edit.":
        "Небо, обличчя, пляма: ця кнопка додає локальну правку.",
    "Before":
        "До",
    "Drag to move them all":
        "Тягніть, щоб перемістити всі",
    "Tone is off":
        "Тон вимкнено",
    "%s clipped":
        "%s вибито",
    "Out":
        "Вихід",
    "Tone":
        "Тон",
    "Spot":
        "Пляма",
    "Everything":
        "Усе",
    "A spot":
        "Пляма",
    "Ground":
        "Земля",
    "Paint it":
        "Намалювати",
    "Everything again":
        "Усе ще раз",
    "A face":
        "Обличчя",
    "Face, eyes, an object: a soft circle":
        "Обличчя, очі, предмет: м'яке коло",
    "A soft edge from the top":
        "М'який перехід згори",
    "A soft edge from the bottom":
        "М'який перехід знизу",
    "Any shape, with a finger":
        "Будь-яка форма, пальцем",
    "A second pass over the whole photo":
        "Другий прохід по всьому фото",
    "A soft circle around the face":
        "М'яке коло навколо обличчя",
    "Face retouch":
        "Ретуш обличчя",
    "Healing spots":
        "Виправлені плями",
    "Full effect":
        "Повний ефект",
    "No effect":
        "Без ефекту",
    "On top of the look":
        "Поверх стилю",
    "Tap a blemish":
        "Торкніться дефекту",
    "Show the skin area":
        "Показати зону шкіри",
    "The photo stays: a local edit is selected":
        "Фото лишається: вибрано локальну правку",
    "Brush":
        "Пензель",
    "Whole photo":
        "Усе фото",
    "Mask":
        "Маска",
    "Feather":
        "Розтушовка",
    "Rotate":
        "Поворот",
    "Bend":
        "Вигин",
    "Flow":
        "Потік",
    "Clarity":
        "Чіткість",
    "Invert":
        "Інвертувати",
    "Edit mask":
        "Редагувати маску",
    "Paint":
        "Малювати",
    "Erase":
        "Стирати",
    "Auto edge":
        "Автокрай",
    "Rename":
        "Перейменувати",
    "Name":
        "Назва",
    "Duplicate":
        "Дублювати",
    "Invert mask":
        "Інвертувати маску",
    "Reset adjustments":
        "Скинути зміни",
    "Check":
        "Перевірте",
    "Move":
        "Посунути",
    "Pinch to resize, twist to rotate":
        "Зведіть пальці, щоб змінити розмір, поверніть, щоб обернути",
    "Reset place":
        "Повернути місце",
    "Kept":
        "Залишені",
    "Rejected":
        "Відхилено",
    "Reject":
        "Відхилити",
    "Keep":
        "Залишити",
    "No kept photos yet":
        "Залишених фото ще немає",
    "Matched to photo %s":
        "Узгоджено з фото %s",
    "Matched to the copied photo":
        "Узгоджено зі скопійованим фото",
    "Matched: On":
        "Узгодження: увімк.",
    "Matched: Off":
        "Узгодження: вимк.",
    "Differences are added to the pasted values. Fine-tune any photo in the editor.":
        "Різниця додається до вставлених значень. Будь-яке фото можна підправити в редакторі.",
    "Another scene, left as pasted":
        "Інша сцена, лишилось як вставлено",
    "JPEG, unchanged":
        "JPEG, без змін",
    "Lost light and shadows are marked":
        "Втрачені світла й тіні позначено",
    "Preset %s":
        "Пресет %s",
    "Preset saved":
        "Пресет збережено",
    "Preset deleted":
        "Пресет видалено",
    "Couldn't save the preset. Free up some space on the phone.":
        "Не вдалося зберегти пресет. Звільніть місце на телефоні.",
    "Applied without the white balance: a JPEG keeps its own":
        "Застосовано без балансу білого: у JPEG лишається свій",
    "Save new":
        "Зберегти",
    "Delete preset":
        "Видалити пресет",
    "Delete preset “%s”?":
        "Видалити пресет «%s»?",
    "Rename preset":
        "Перейменувати пресет",
    "Save the edits of a photo to put them on others with one tap.":
        "Збережіть правки фото, щоб накладати їх на інші одним дотиком.",
    "Save preset":
        "Зберегти пресет",
    "%s: put on %s photos":
        "«%s» накладено, фото: %s",
    "Undo preset":
        "Скасувати пресет",
    "Presets":
        "Пресети",
    "Back to %s":
        "Назад: %s",
    "Show":
        "Показати",
    "Touch and hold to compare":
        "Утримайте, щоб порівняти",
    "Hold the photo to see it before your edits.":
        "Утримуйте фото, щоб побачити його до правок.",
    "Aspect":
        "Пропорції",
    "Only for the whole photo":
        "Лише для всього фото",
    "Copy some edits…":
        "Копіювати деякі правки…",
    "Presets…":
        "Пресети…",
    "Show histogram":
        "Показувати гістограму",
    "Choose parts":
        "Обрати частини",
    "Shows the other photos":
        "Показує інші фото",
    "Lightness":
        "Світлота",
    "Curve and Levels":
        "Крива і рівні",
    "Aspect ratio":
        "Пропорції",
    "Rotate 90°":
        "Повернути 90°",
    "Flip":
        "Віддзеркалити",
    "Straighten":
        "Вирівняти",
    "Vertical":
        "Вертикаль",
    "Horizontal":
        "Горизонталь",
    "Free":
        "Вільно",
    "Original":
        "Як у фото",
    "Horizontal shape":
        "Горизонтальна рамка",
    "Vertical shape":
        "Вертикальна рамка",
    "Crop frame":
        "Рамка кадрування",
    "%s of the width, %s of the height":
        "%s ширини, %s висоти",
    "Choose a look to set its strength":
        "Оберіть плівку, щоб змінити її силу",
    "The film look is already in this %s":
        "Плівка вже накладена в цьому %s",
    "Sharpening":
        "Різкість",
    "Noise":
        "Шум",
    "Color noise":
        "Кольоровий шум",
    "Pick white in the photo":
        "Вибрати біле на фото",
    "Tap something grey or white":
        "Торкніться чогось сірого чи білого",
    "Too bright, try another spot":
        "Занадто яскраво, спробуйте інше місце",
    "Bloom":
        "Сяйво",
    "Local contrast":
        "Лок. контраст",
    "Skin":
        "Шкіра",
    "Heal":
        "Зцілення",
    "Clone":
        "Клон",
    "Amount":
        "Сила",
    "Blemishes":
        "Плями",
    "Skin even":
        "Рівний тон",
    "Redness":
        "Почервоніння",
    "Under-eyes":
        "Під очима",
    "Lines":
        "Зморшки",
    "Shine":
        "Блиск",
    "Opacity":
        "Непрозорість",
    "Mixed":
        "Різні",
    "No faces found":
        "Облич не знайдено",
    "If there is one, tap it on the photo. Heal works on any photo.":
        "Якщо обличчя є, торкніться його на фото. Зцілення працює на будь-якому фото.",
    "Select a face":
        "Вибрати обличчя",
    "Open Heal":
        "До зцілення",
    "Getting the face ready…":
        "Готую обличчя…",
    "Looking for faces…":
        "Шукаю обличчя…",
    "Tap the face that was missed":
        "Торкніться пропущеного обличчя",
    "No face could be made out there":
        "Там не видно обличчя",
    "All faces":
        "Усі обличчя",
    "Add a face":
        "Додати обличчя",
    "Face %s of %s":
        "Обличчя %s з %s",
    "Tap again to look closer":
        "Торкніться ще раз, щоб наблизити",
    "Delete spot":
        "Видалити точку",
    "Auto retouch":
        "Авто ретуш",
    "The retouch is already automatic":
        "Ретуш уже автоматична",
    "A photo can have %s spots":
        "На фото може бути %s точок",
    "Eyes & teeth":
        "Очі й зуби",
    "Eye whites":
        "Білки",
    "Iris light":
        "Світло очей",
    "Iris color":
        "Колір очей",
    "Sharpness":
        "Чіткість",
    "Teeth":
        "Зуби",
    "In Photos":
        "У «Фото»",
    "Save to":
        "Куди зберігати",
    "Album RawBoy Camera, and in iCloud Photos":
        "Альбом RawBoy Camera, а також iCloud Photos",
    "Only in RawBoy":
        "Лише в RawBoy",
    "Only in the gallery inside the app":
        "Тільки в галереї всередині застосунку",
    "In RawBoy now":
        "Зараз у RawBoy",
    "For new photos and videos. What is saved already stays where it is.":
        "Для нових фото й відео. Те, що вже збережено, лишається на місці.",
    "Kept in RawBoy with the JPEG":
        "Зберігається в RawBoy разом із JPEG",
    "RAW only, kept in RawBoy":
        "Лише RAW, зберігається в RawBoy",
    "Save only in RawBoy?":
        "Зберігати лише в RawBoy?",
    "Turn on":
        "Увімкнути",
    "Turn off":
        "Вимкнути",
    "%s of %s could not be prepared for sharing":
        "%s із %s не вдалося підготувати для надсилання",
    "Halation":
        "Ореол",
    "Double tap to switch on or off. Hold for more choices":
        "Двічі торкніться, щоб увімкнути або вимкнути. Утримуйте для інших варіантів",
    "New photos and videos will be only in RawBoy's gallery. They won't be in Photos or iCloud Photos. If you delete RawBoy, they go with it.":
        "Нові фото й відео будуть тільки в галереї RawBoy. У «Фото» та iCloud Photos їх не буде. Якщо видалити RawBoy, вони зникнуть разом із ним.",
    "Videos":
        "Відео",
    "Timelapses":
        "Таймлапси",
    "Show in the gallery":
        "Показати в галереї",
    "Save photos and videos to Photos":
        "Зберегти фото й відео у «Фото»",
    "The files are in Files › On My iPhone › RawBoy Camera, and in the phone's backup. Timelapses are not in the backup.":
        "Файли лежать у «Файли» › На моєму iPhone › RawBoy Camera і входять у резервну копію телефона. Таймлапси в резервну копію не входять.",
    "Saving to Photos: %s of %s":
        "Збереження у «Фото»: %s із %s",
    "To Photos":
        "У «Фото»",
    "Stored in":
        "Де зберігається",
    "RawBoy and Photos":
        "RawBoy і «Фото»",
    "Delete the photo?":
        "Видалити фото?",
    "Delete the video?":
        "Видалити відео?",
    "Delete photos: %s?":
        "Видалити фото: %s?",
    "Delete videos: %s?":
        "Видалити відео: %s?",
    "Delete photos and videos: %s?":
        "Видалити фото й відео: %s?",
    "It is only in RawBoy and can't be restored.":
        "Воно є лише в RawBoy. Відновити його не вийде.",
    "They are only in RawBoy and can't be restored.":
        "Вони є лише в RawBoy. Відновити їх не вийде.",
    "%s of them are only in RawBoy and can't be restored. Copies in Photos stay.":
        "Лише в RawBoy: %s. Відновити їх не вийде. Копії у «Фото» лишаться.",
    "The copy in Photos stays.":
        "Копія у «Фото» лишиться.",
    "RawBoy can't check whether the copy is still in Photos: it has no access.":
        "RawBoy не може перевірити, чи копія досі є у «Фото»: немає доступу.",
    "Allow Photos access in Settings to save there.":
        "Дозвольте доступ до «Фото» в Налаштуваннях, щоб зберігати туди.",
    "Not enough space on the phone to save to Photos.":
        "Бракує місця на телефоні, щоб зберегти у «Фото».",
    "Not saved to Photos: %s of %s.":
        "Не збережено у «Фото»: %s із %s.",
    "Saved to Photos › %s":
        "Збережено у «Фото» › %s",
    "No access to Photos. The shot is in RawBoy for now.":
        "Немає доступу до «Фото». Знімок поки в RawBoy.",
    "Keep here":
        "Лишити тут",
    "%s. Video saved in RawBoy":
        "%s. Відео збережено в RawBoy",
    "Video saved in RawBoy":
        "Відео збережено в RawBoy",
    "Could not keep the timelapse. The recording is kept: it is in the gallery at the next start.":
        "Не вдалося залишити таймлапс. Запис збережено: після наступного запуску він буде в галереї.",
    "It is no longer in RawBoy.":
        "Його більше немає в RawBoy.",
    "The whole series":
        "Уся серія",
    "Back to how it was shot":
        "Повернути як знято",
    "The frames can't be opened. If they are on an SSD, connect it.":
        "Кадри не відкриваються. Якщо вони на SSD, під'єднайте його.",
    "as shot":
        "як знято",
    "preview":
        "перегляд",
    "Pause":
        "Пауза",
    "The look is the same on every frame of the series.":
        "Стиль однаковий на всіх кадрах серії.",
    "Frames per second":
        "Кадрів за секунду",
    "Which frames to take":
        "Які кадри брати",
    "Every 2nd":
        "Кожен 2-й",
    "Every 4th":
        "Кожен 4-й",
    "Clip":
        "Кліп",
    "Drag the picture to choose what stays in the frame.":
        "Потягніть картинку, щоб вибрати, що лишиться в кадрі.",
    "clip %s":
        "кліп %s",
    "%s fps":
        "%s к/с",
    "Fast video":
        "Швидке відео",
    "Final video":
        "Фінальне відео",
    "under 1 min":
        "до 1 хв",
    "≈ %s min":
        "≈ %s хв",
    "ready":
        "готове",
    "The video is ready":
        "Відео готове",
    "The GIF is ready":
        "GIF готовий",
    "Save or share":
        "Зберегти або надіслати",
    "%s px · %s fps":
        "%s px · %s к/с",
    "Originals to Files":
        "Оригінали у Файли",
    "The time is approximate and depends on how warm the iPhone is. When the video or the GIF is ready, the iPhone's menu opens: save it or share it.":
        "Час приблизний і залежить від нагріву iPhone. Коли відео або GIF готові, відкриється меню iPhone: зберегти або поділитися.",
    "Making the GIF":
        "Готуємо GIF",
    "Making the video":
        "Готуємо відео",
    "The export goes on while RawBoy is open. The series' tile shows how far it is.":
        "Експорт триває, поки RawBoy відкритий. Прогрес видно на плитці в медіатеці.",
    "Not enough memory for the video":
        "Не вистачає пам'яті для відео",
    "Keep only the video":
        "Лишити тільки відео",
    "Delete the series":
        "Видалити серію",
    "Keep only the video?":
        "Лишити тільки відео?",
    "Delete the originals":
        "Видалити оригінали",
    "%s originals (≈ %s) are gone for good. The %s video, %s, stays in the gallery.":
        "%s оригіналів (≈ %s) зникнуть назавжди. Відео %s, %s, лишиться в медіатеці.",
    "%s originals (≈ %s) and the videos made of them are gone for good. Copies saved elsewhere stay.":
        "%s оригіналів (≈ %s) і зроблені з них відео зникнуть назавжди. Копії, збережені деінде, лишаться.",
    "The video could not be kept, so nothing was deleted.":
        "Не вдалося зберегти відео, тому нічого не видалено.",
    "%s originals (≈ %s) are gone for good.":
        "%s оригіналів (≈ %s) зникнуть назавжди.",
    "Export %s%%":
        "Експорт %s%%",
    "interrupted":
        "перервано",
    "Quick":
        "Швидкий",
    "Interval":
        "Інтервал",
    "every %s":
        "кожні %s",
    "until stopped":
        "до зупинки",
    "Smooth exposure":
        "Плавна експозиція",
    "ISO or shutter is set by hand":
        "ISO або витримку задано вручну",
    "When it gets dark, the camera adds light little by little. The brightness doesn't jump.":
        "Коли темнішає, камера плавно додає світла. Яскравість не стрибає.",
    "Close the hint":
        "Закрити підказку",
    "taken %s":
        "знято %s",
    "%s more needed":
        "треба ще %s",
    "an hour":
        "за годину",
    "clip now %s":
        "зараз кліп %s",
    "Stop the series":
        "Зупинити серію",
    "Start the series":
        "Почати серію",
    "frame in %s s":
        "кадр за %s с",
    "next frame in %s s":
        "наступний кадр за %s с",
    "Touch to light the screen":
        "Торкніться, щоб увімкнути екран",
    "The screen goes dark in %s s. The series goes on.":
        "Екран згасне за %s с. Зйомка триватиме.",
    "Series done: %s, a clip of %s. It is in the RawBoy gallery.":
        "Серію знято: %s, кліп %s. Вона в медіатеці RawBoy.",
    "The timelapse is in the RawBoy gallery.":
        "Таймлапс у медіатеці RawBoy.",
    "Go on":
        "Продовжити",
    "FRAME":
        "КАДР",
    "Goes back to the whole frame":
        "Повертає повний кадр",
    "This lens can't shoot this format: pick another one":
        "Цей об'єктив не знімає в такому форматі: виберіть інший",
    "The shutter is as long as the interval: make one of them shorter or longer":
        "Витримка майже така ж довга, як інтервал: змініть одне з них",
    "The camera is still measuring the light: try again":
        "Камера ще вимірює світло: спробуйте ще раз",
    "Could not start the series: %s":
        "Не вдалося почати серію: %s",
    "Not one frame was taken: the series is not kept":
        "Не знято жодного кадру, тож серію не збережено",
    "Almost no space left. The series has ended, %s kept.":
        "Місце майже закінчилося. Серію завершено, збережено %s.",
    "The SSD was disconnected and the series stopped, %s taken. Connect it to open the series.":
        "SSD від'єднано, серію зупинено: знято %s. Під'єднайте SSD, щоб її відкрити.",
    "This lens can't shoot %s":
        "Цей об'єктив не знімає %s",
    "Locking or leaving RawBoy ends the series":
        "Блокування чи вихід із RawBoy завершить серію",
    "Not charging · locking or leaving ends the series":
        "Без зарядки · блокування чи вихід завершить серію",
    "Don't press the side button: it ends the series":
        "Не натискайте бічну кнопку: серія завершиться",
    "Hide":
        "Згорнути",
    "Stop the export":
        "Зупинити експорт",
    "Stop the export?":
        "Зупинити експорт?",
    "This camera can't shoot a series":
        "Ця камера не знімає серії",
    "This camera has no RAW":
        "Ця камера не знімає RAW",
    "Another series is being exported. Start this one when it ends.":
        "Зараз експортується інша серія. Цю запустіть, коли вона закінчиться.",
    "The SSD is not connected. Press again to shoot to the iPhone":
        "SSD не під'єднано. Натисніть ще раз, щоб знімати на iPhone",
    "The next export starts over.":
        "Наступний експорт почнеться спочатку.",
    "The iPhone got too hot. The series has ended, %s kept.":
        "iPhone перегрівся. Серію завершено, збережено %s.",
    "Battery at 5%%. The series has ended, %s kept.":
        "Заряд 5%%. Серію завершено, збережено %s.",
    "The series was interrupted. %s kept: a clip can be made of them.":
        "Зйомку перервано. Збережено %s, їх можна змонтувати.",
    "On %s: back to the phone":
        "Пишемо на %s: повернути на телефон",
    "Save to an SSD…":
        "Зберігати на SSD…",
    "The series is written to the SSD. Don't disconnect it while shooting.":
        "Серія пишеться на SSD. Не від'єднуйте його, поки триває зйомка.",
    "This folder can't be used: pick another one.":
        "Цю папку не можна використати: виберіть іншу.",
    "%s s":
        "%s с",
    "%s h":
        "%s год",
    "TIMELAPSE has two ways: Quick takes a short video, Interval takes a frame every few seconds for hours. For Interval put the phone on a tripod and plug it in. Locking the iPhone or leaving RawBoy ends the series.":
        "Таймлапс має два режими: «Швидкий» знімає коротке відео, «Інтервал» годинами робить по кадру кожні кілька секунд. Для інтервалу поставте телефон на штатив і під'єднайте до зарядки. Блокування iPhone чи вихід із RawBoy завершує серію.",
    "The originals are on an SSD that isn't connected":
        "Оригінали на SSD, який не під'єднано",
    "Remove from the gallery only":
        "Прибрати лише з медіатеки",
    "Connect it to delete them too.":
        "Під'єднайте його, щоб видалити і їх.",
    "The iPhone is too hot. The export goes on by itself when it cools down.":
        "iPhone перегрівся. Експорт продовжиться сам, коли він охолоне.",
    "The series did not start: try again":
        "Серія не почалась: спробуйте ще раз",
    "A finished photo, the lightest":
        "Готове фото, найлегше",
    "A finished photo for any app":
        "Готове фото для всіх апок",
    "For edits: night, sky":
        "Для правок: ніч, небо",
    "The most detail":
        "Найбільше деталей",
    "How each frame is kept":
        "Як зберігати кожен кадр",
    "the whole series":
        "уся серія",
    "an hour gives %s of video":
        "за годину %s відео",
    "video %s":
        "відео %s",
    "%s, but only %s free":
        "%s, а вільно лише %s",
    "%s free on the iPhone":
        "на iPhone вільно %s",
    "%s free on the SSD":
        "на SSD вільно %s",
    "%s missing":
        "бракує %s",
    "ends by itself when the space does, in %s":
        "місця на %s, далі зупиниться сама",
    "4K export %s":
        "експорт 4K %s",
    "Not enough space for this series: %s missing. Choose a lighter format, a shorter series or an SSD.":
        "Для цієї серії бракує %s. Виберіть легший формат, коротшу серію або SSD.",
    "Frames that couldn't be read: %s. A neighbouring frame stands in for each.":
        "Не вдалося прочитати кадрів: %s. Замість кожного стоїть сусідній.",
    "Cancel the start":
        "Скасувати старт",
    "The series is about to start. Press again to cancel":
        "Серія зараз почнеться. Щоб скасувати, натисніть ще раз",
    "Files":
        "Файли",
    "What to keep":
        "Що зберігати",
    "Photo + RAW":
        "Фото + RAW",
    "HEIC instead of JPEG":
        "HEIC замість JPEG",
    "Smaller photos: %s px on the long side.":
        "Менші фото: %s px по довшій стороні.",
    "For new photos and videos.":
        "Для нових фото й відео.",
    "ProRAW is cleaner in low light.":
        "ProRAW чистіший при слабкому світлі.",
    "Compress (JPEG XL)":
        "Стискати (JPEG XL)",
    "Smaller DNG with slight loss. Some apps can't open them. A RAW or ProRAW timelapse is compressed after the series. Not yet: 48 MP ProRAW, SSD timelapses and RAW timelapses of the front camera.":
        "Менші DNG з невеликими втратами. Деякі програми їх не відкривають. Таймлапс у RAW чи ProRAW стискається після серії. Поки ні: ProRAW 48 МП, таймлапси на SSD і RAW-таймлапси з фронтальної камери.",
    "Compressing RAW. You can keep shooting.":
        "Стискаю RAW. Знімати можна далі.",
    "Compressing RAW":
        "Стискаю RAW",
    "Not enough space to compress. The RAW files are as they were.":
        "Немає місця, щоб стиснути. RAW лишилися як були.",
    "%s, compressed %s":
        "%s, стиснуто %s",
    "Photos and Files show it.":
        "Його показують «Фото» й «Файли».",
    "Auto: 4 frames in dim light, more in the dark.":
        "Авто: 4 кадри при слабкому світлі, більше в темряві.",
    "More frames: cleaner shadows, a longer wait.":
        "Більше кадрів: чистіші тіні, довше чекати.",
    "Highlight bracket":
        "Брекетинг світлих тонів",
    "Experimental: two −2 EV frames save bright areas.":
        "Експеримент: два кадри −2 EV рятують яскраві місця.",
    "Range (DR)":
        "Діапазон (DR)",
    "Softer highlights for DR +1 and +2. Auto turns DR on only when bright areas are about to clip.":
        "М’якші світлі тони для DR +1 і +2. Auto вмикає DR, лише коли яскраві місця ось-ось пересвітяться.",
    "Local tone":
        "Локальне тонування",
    "Experimental: opens dark areas on DR shots. Skipped when the phone is hot.":
        "Експеримент: відкриває темні ділянки на кадрах з DR. Пропускається, коли телефон гарячий.",
    "Curve + local tone":
        "Крива + тонування",
    "RAW compression":
        "Стиснення RAW",
    "Original without compression":
        "Оригінал без стиснення",
    "Smaller DNG, slight loss":
        "Менший DNG, невеликі втрати",
    "Touch and hold RAW at the top to save RAW compressed (JPEG XL) or not.":
        "Утримуйте RAW угорі, щоб вибрати, чи стискати RAW (JPEG XL).",
    // The Color Editor.
    "Colors":
        "Кольори",
    "Hue":
        "Колірний тон",
    "Range":
        "Діапазон",
    "Pink":
        "Рожевий",
    "Brown":
        "Коричневий",
    "Lilac":
        "Бузковий",
    "Teal":
        "Бірюзовий",
    "Violet":
        "Фіолетовий",
    "A black and white photo has no colors to pick":
        "У чорно-білому фото немає кольорів",
    "No more than 8 colors":
        "Не більше 8 кольорів",
    "There is almost no color here. Try another spot":
        "Тут майже немає кольору. Спробуйте інше місце",
    "Tap a color in the photo":
        "Торкніться кольору на фото",
    "Pick a color in the photo":
        "Узяти колір із фото",
    "Take %s":
        "Узяти: %s",
    "Show what the color reaches":
        "Показати, що охоплює колір",
    "Color options":
        "Дії з кольором",
]
