# FigCraft для дизайн-системи RawBoy Camera (iOS): налаштування (macOS і Windows)

Інструкція для Claude Code. Спершу визнач ОС і виконуй свою гілку в розділах 1–3.

- **macOS:** перевірено на Mac із FigCraft 0.21.0 (крім Homebrew: там застосунок встановлений не через нього).
- **Windows:** **на Windows нічого не перевірялось.** Усе взято з офіційної документації та файлів інсталятора FigCraft.

## 0. Вимоги

- macOS 11+ (Apple silicon чи Intel) або Windows 10+ (x64 чи ARM64).
- Claude Code.
- Клон репозиторію `lexusag/RawBoy`.

## 1. Встановити FigCraft

Офіційні джерела: <https://github.com/storytold/figcraft> (релізи: <https://github.com/storytold/figcraft/releases/latest>) і <https://getartcraft.com/apps/figcraft>. Не плутати з плагіном для Figma `DivikWu/figcraft`, це інший проєкт.

FigCraft називає себе alpha і часто оновлюється, тому новіша за 0.21.0 версія може поводитись інакше.

### macOS

```bash
brew install --cask figcraft
```

Або підписаний застосунок із релізів у `/Applications/FigCraft.app`. Перевірка:

```bash
/Applications/FigCraft.app/Contents/MacOS/figcraft-cli -V
```

### Windows (не перевірено)

З релізів взяти `figcraft-<версія>-windows-x64.msi` (або `-arm64.msi`). Є і `-portable.zip`.

За файлом інсталятора, встановлення для всіх користувачів іде в `C:\Program Files\ArtCraft\FigCraft\` (`figcraft.exe` і `figcraft-cli.exe`). При встановленні лише для себе чи з portable zip шлях інший: знайти його і підставити в команди нижче. Перевірка (PowerShell):

```powershell
& "C:\Program Files\ArtCraft\FigCraft\figcraft-cli.exe" -V
```

## 2. Шрифти

Макети використовують **SF Pro Text**, **SF Pro Display**, **SF Mono** та **Inter**. Inter за документацією FigCraft вбудований у релізні збірки.

### macOS

Встановити SF Pro і SF Mono з <https://developer.apple.com/fonts/>, потім перезапустити FigCraft.

### Windows

- Apple роздає ці шрифти як інсталятори для macOS. За відомим нам (старішим) текстом ліцензії вони призначені лише для макетів інтерфейсів під платформи Apple. Чи дозволяє чинна ліцензія встановлення на Windows, ми не підтвердили. Людина має прочитати ліцензію сама. Не копіювати шрифти з чужого Mac і не качати з неофіційних сайтів.
- Без SF Pro FigCraft, за документацією, малює його через Inter, назва шрифту в шарах зберігається. Чим замінюється SF Mono, не перевірено.
- Ширина тексту при цьому інша: переноси й розміри auto-layout можуть відрізнятись від Mac. Тому на Windows без SF Pro **не експортувати PNG у репозиторій, не зберігати правки верстки** і не вважати зсуви тексту помилками дизайну.

## 3. Підключити MCP

Команду `claude mcp add` виконувати в корені клону RawBoy. Якщо FigCraft уже відкритий, спершу закрити його (зберігши роботу), інакше `--control` не подіє.

### macOS

```bash
claude mcp add figcraft -s local -- /Applications/FigCraft.app/Contents/MacOS/figcraft-cli mcp --attach 47800
```

```bash
open -a /Applications/FigCraft.app --args --control 47800
```

### Windows (не перевірено, PowerShell)

```powershell
claude mcp add figcraft -s local -- "C:\Program Files\ArtCraft\FigCraft\figcraft-cli.exe" mcp --attach 47800
```

```powershell
& "C:\Program Files\ArtCraft\FigCraft\figcraft.exe" --control 47800
```

Якщо PowerShell зіпсує аргументи після `--`, виконати ту саму команду `claude mcp add` у `cmd`.

### Далі для обох ОС

Перезапустити сесію Claude Code. Токен доступу `figcraft-cli` читає сам, прописувати його ніде не треба.

`--attach` позначений у FigCraft 0.21.0 як **застарілий** і колись зникне. Ми на Mac працюємо саме так. Офіційна заміна: увімкнути *Preferences › Integrations › AI agents › Let AI agents use this window* (це робить людина, не агент) і зареєструвати `figcraft-cli mcp` з `--automation-read-root` та `--automation-write-root`. Деталі: <https://github.com/storytold/figcraft/blob/main/docs/mcp.md>. Цей варіант ми не перевіряли.

## 4. Відкрити файл

`design/ios-camera/RawBoy PhotoCam.figcraft` (File ▸ Open у FigCraft).

Перед правками оновити клон (`git pull`) і запитати в Alex, чи ніхто зараз не редагує файл: `.figcraft` це архів, і git не зможе злити дві версії.

## 5. Перевірка, що MCP працює

1. `claude mcp get figcraft` показує `Connected`. Це ще не доводить, що є зв'язок із вікном.
2. У сесії викликати `inspect_document`: мають повернутися сторінки `00 Design System`, `01 Viewfinder` тощо. Порожній документ `Untitled` означає, що агент не під'єднаний до вікна з файлом.
3. Викликати `screenshot` сторінки 00 і перевірити шрифти (на Windows без SF Pro очікувано буде Inter).

## 6. Правила дизайн-системи

Спершу прочитати `design/ios-camera/README.md`: там таблиця сторінок, головне правило і список недоробок.

- Джерело правди це код у `ios/Camera`. Файл іде за кодом. Значення токенів мають збігатися з кодом.
- Спершу сторінка **00 Design System**: новий або змінений UI спочатку стає компонентом там.
- Екрани використовують лише інстанси компонентів, без разових копій.
- Заливки прив'язані до змінних **RB Tokens**, текст до текстових стилів **RB**.
- В одній сесії відкритий лише один документ. Два агенти не редагують файл одночасно.
- Відхилені варіанти видаляти.
- Жодних фото людей у прикладах.
- В одній зміні з правкою: оновити `.figcraft`, експортувати PNG (`00-design-system.png`, `screens/`) і оновити таблицю в README.
- Локальні бекапи і `ref/` не комітити.

## 7. Коли спершу FigCraft, а коли одразу код

Зміна вигляду RawBoy Camera на iOS (новий екран, новий компонент, інший вигляд наявного) починається у FigCraft, потім іде код. Виправлення помилок, падінь, нагріву, текстів і всього, що не змінює вигляд, цього не потребує. Правило стосується лише `ios/Camera`.

На деяких сторінках показано ще не реалізоване: вони позначені в таблиці README як «partly in code» або «proposal».
