# mRemoteNXT

> English: see [README.md](README.md)

[![Downloads](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=downloads&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases)
[![Latest release](https://img.shields.io/github/v/release/cremenescu/mRemoteNXT?label=latest&color=blue)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Downloads of latest](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/latest/total?label=downloads%40latest&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Stars](https://img.shields.io/github/stars/cremenescu/mRemoteNXT?label=stars&color=yellow)](https://github.com/cremenescu/mRemoteNXT/stargazers)
[![Forks](https://img.shields.io/github/forks/cremenescu/mRemoteNXT?label=forks&color=lightgrey)](https://github.com/cremenescu/mRemoteNXT/forks)
[![License](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)](LICENSE)

Client multi-protocol pentru macOS (SSH, RDP, Telnet, SFTP, HTTP/HTTPS), cu
import nativ al fisierelor `confCons.xml` din **mRemoteNG**.

Scris ca alternativa nativa Mac pentru cei care folosesc mRemoteNG pe Windows
si nu vor sa renunte la arborele de conexiuni, parolele criptate si layout-ul
cu tab-uri si paneluri.

> Status: **beta**. Functional zilnic pe ~700 conexiuni reale, dar sunt
> features lipsa si bug-uri care apar pe configuri exotice. Vezi
> [Limitari cunoscute](#limitari-cunoscute).

## Descarcari

<!-- downloads:start -->

| Versiune | Publicata | Descarcari |
|---|---|---|
| **v0.10.0-beta** (ultima) | 2026-12-04 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.10.0-beta/total?label=v0.10.0&color=44cc11) |
| v0.9.1-beta | 2026-11-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.1-beta/total?label=v0.9.1&color=44cc11) |
| v0.9.0-beta | 2026-11-24 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.0-beta/total?label=v0.9.0&color=44cc11) |
| v0.8.15-alpha | 2026-10-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.15-alpha/total?label=v0.8.15&color=44cc11) |
| v0.8.14-alpha | 2026-10-07 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.14-alpha/total?label=v0.8.14&color=44cc11) |
| v0.8.13-alpha | 2026-09-11 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.13-alpha/total?label=v0.8.13&color=44cc11) |
| **Toate versiunile** | | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=total&color=44cc11) |

<!-- downloads:end -->

## Capturi de ecran

*(de adaugat — porneste app-ul cu un confCons.xml de test.)*

## Ce merge

- **Import direct** `confCons.xml` (schemele 2.6-2.9, passphrase-ul implicit al mRemoteNG
  sau propriu, inclusiv fisiere criptate integral; salvat inapoi cum il scrie aceeasi
  versiune de mRemoteNG). Crypto validat byte-exact (PBKDF2-HMAC-SHA1 + AES-256-GCM).
- **Arbore de conexiuni** cu foldere, mostenire de atribute, drag&drop reorder,
  iconite originale mRemoteNG, linii de ghidaj.
- **Paneluri** — gruparea conexiunilor in tab-uri de top, ca pe Windows.
- **Cautare / filtru** pe nume, host, protocol, descriere.
- **SSH** + **Telnet** embedat in tab (PTY peste `ssh`/`telnet` de sistem,
  prin SwiftTerm). Copy-on-select, click-dreapta = paste (stil PuTTY). Jump
  host: un server se atinge prin alta conexiune SSH din arbore (`ssh -J`).
- **SFTP** in terminal (click-dreapta pe conexiune SSH → "Transfer fisiere").
- **RDP** embedat prin **FreeRDP** (canalele GFX/disp/cliprdr cablate manual,
  resize live, scaling DPI corect pe Retina, Ctrl+Alt+Del prin meniu sau
  Ctrl+Option+Delete). Fisiere copiate in ambele sensuri intre Finder si
  Explorer, layout-ul tastaturii Mac anuntat Windows-ului, Remote Desktop Gateway
  din setarile per conexiune ale mRemoteNG si full screen care ii da sesiunii
  tot ecranul.
- **Fisiere `.rdp`**: File › Importa fisiere RDP le adauga in arbore; deschise
  din Finder sau ca link `rdp://`, se conecteaza direct.
- **VNC** embedat prin **LibVNCClient**: parola VNC, autentificarea Apple spre
  Screen Sharing-ul unui Mac, logon-ul Windows al UltraVNC (MS-Logon) si VeNCrypt
  TLS. Scalarea si view-only vin din fisier si se schimba pe sesiune din meniul
  tab-ului; textul copiat pe Mac ajunge pe calculatorul de la distanta si invers.
- **HTTP / HTTPS** embedat in `WKWebView` cu autofill pentru user + parola din
  arbore (util pentru web-UI de routere / iLO / switch-uri).
- **External Tools** cu macro-uri (`%Host% %Username% %Port% %Password%
  %Domain% %Name%`) — rulate intr-un tab terminal.
- **Credentiale din 1Password**, cu atributele mRemoteNG: o conexiune, un folder
  sau un Remote Desktop Gateway arata spre un item (`op://vault/item`), iar unealta
  de linie de comanda 1Password il citeste cand se deschide conexiunea. Nimic din ce
  se citeste nu se tine minte si nu se scrie in fisier. Cheile SSH merg prin agentul
  1Password. Cere [`op`](https://developer.1password.com/docs/cli/get-started/) si
  „Integrate with 1Password CLI" activat in 1Password.
- **Editor de conexiune** asezat ca System Settings: General, Conexiune si
  Credentiale, apoi paginile protocolului (afisarea, resursele locale si
  gateway-ul la RDP, afisarea la VNC) si Avansat, cu cautare. Un camp care vine
  de la un folder se termina intr-un lant si numeste folderul; un folder tine
  valorile de la care pornesc conexiunile din el. Plus panoul de sub arbore cu
  host / user / parola, click-to-copy si aceleasi lanturi.
- **Salvare cu backup automat** in `backups/confCons-<timestamp>.xml` la
  fiecare scriere (fisierul tau original nu se pierde niciodata).
- **Teme terminal** (Implicit, Solarized, Dracula, etc.), font reglabil
  live, zoom Cmd+/Cmd-.
- **Interfata in engleza, franceza, poloneza, portugheza braziliana, romana si
  turca**, comutabila din Setari fara restart (sau dupa limba sistemului).

### Copierea fisierelor din Windows pe Mac

Fisierele copiate in Explorer se lipesc in Finder cu ⌘V; nimic nu se transfera
pana nu dai paste, iar o fereastra arata progresul. Ajung in Finder printr-un
file provider macOS, pe care macOS il tine oprit pana il permiti o data:
**System Settings › General › Login Items & Extensions › File Providers ›
mRemoteNXT**. Prima copiere care il gaseste oprit iti spune asta:

<img src="examples/screenshots/file-provider-prompt.png" width="279" alt="Dialogul afisat cand file provider-ul e oprit, cu un buton care deschide System Settings">

## Ce NU merge inca

- Setarile 1Password intr-un fisier cu schema 2.6: mRemoteNG 1.76 nu le cunoaste si le
  pierde cand salveaza.
- Schema 2.5 si mai vechi (mRemoteNG inainte de 1.76): criptarea lor veche nu e citita,
  deci parolele salvate si criptarea integrala din acele fisiere nu se deschid.
- Tab inheritance pentru `Panel` peste niveluri multiple — partial.
- RDP: redirect sunet; redirectarea de drive-uri e un singur folder partajat,
  nu drive-uri intregi.
- VNC: o conexiune setata sa treaca printr-un proxy nu se deschide (tab-ul spune de
  ce); clipboard-ul duce doar text; TLS-ul anonim din QEMU cere un `dh-params.pem` in
  folderul lui de credentiale.
- Aplicatiile externe (noduri `IntApp`) ruleaza tool-ul extern intr-un tab de terminal; un
  program grafic se deschide in fereastra lui, nu andocat in tab.
- Quick Connect (URL `ssh://user@host:port`) din CLI.

## Cerinte sistem

- macOS 14 (Sonoma) sau mai nou.
- Xcode 16+ (cu Metal Toolchain — vezi [BUILD.md](BUILD.md)).
- Homebrew cu `freerdp` (3.x) si `xcodegen`.

## Instalare

Descarca ultimul `.dmg` din
[Releases](https://github.com/cremenescu/mRemoteNXT/releases), deschide-l,
trage app-ul in folderul Applications si deschide-l.

App-ul e **semnat cu Developer ID si notarizat de Apple**, deci porneste
fara niciun warning Gatekeeper si fara workaround cu `xattr`. Pentru build
local vezi [BUILD.md](BUILD.md).

## Cum contribui

Rapoartele de bug, traducerile si pull request-urile sunt binevenite; detaliile sunt in
[CONTRIBUTING.md](CONTRIBUTING.md). Lucrul se face pe `develop`, ramura implicita, iar
orice schimbare ajunge acolo printr-un pull request, inclusiv cele ale autorului. `main`
are exact ultimul release: la release, `develop` intra in `main` printr-un pull request,
iar tag-ul se pune acolo.

## Licenta

**GPL-2.0-or-later**. Vezi [LICENSE](LICENSE).

Folosesc iconite preluate din proiectul oficial
[mRemoteNG](https://github.com/mRemoteNG/mRemoteNG) (GPL-2.0), motiv pentru
care si acest proiect este sub aceeasi licenta. Codul si formatul `confCons.xml`
au fost re-implementate independent (nu e port de cod) din observarea
fisierelor reale produse de mRemoteNG.

## Crediti / dependinte

- [mRemoteNG](https://github.com/mRemoteNG/mRemoteNG) — formatul `confCons.xml`
  si setul de iconite (GPL-2.0).
- [FreeRDP](https://github.com/FreeRDP/FreeRDP) — RDP client library
  (Apache-2.0).
- [LibVNCServer](https://github.com/LibVNC/libvncserver) — VNC client library,
  LibVNCClient (GPL-2.0-or-later).
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) — terminal emulator
  (MIT).
- Apple SwiftUI / AppKit / WebKit / CryptoKit / CommonCrypto.

## Repository-uri impostor

Singurul repo oficial mRemoteNXT este
**<https://github.com/cremenescu/mRemoteNXT>**. Release-urile (`.dmg`) se
publica doar acolo.

Orice alt repo de pe GitHub care foloseste numele "mRemoteNXT" nu are
legatura cu acest proiect si poate fi malitios. Proiectul e **doar Swift**
— daca un repo care zice ca e mRemoteNXT contine Lua, Python, JavaScript
sau executabile gata facute, nu-l clona si nu rula nimic din el.

## Disclaimer

Acest proiect nu este afiliat cu, nu este sustinut de si nu este garantat de
echipa mRemoteNG. "mRemoteNG" este folosit doar ca referinta de
compatibilitate de format.

## Autor

Razvan Cremenescu — <https://github.com/cremenescu>

## Contributori

Multumiri tuturor celor care au contribuit la mRemoteNXT:

- [@LeMarchini](https://github.com/LeMarchini) — localizare portugheza braziliana.
- [@emircankavas](https://github.com/emircankavas) — localizare turceasca, si
  cele doua raportari de tastatura din spatele lui 0.8.6 si 0.8.9, care au
  reparat Option/AltGr pentru orice aranjament, nu doar pentru turca.
- [@vurmil](https://github.com/vurmil) — localizare poloneza, actiunea de
  duplicare conexiune/folder, fix-ul pentru context menu pe zona goala
  din sidebar, si guide lines clasice in arbore + badge pe conexiunile active.

Pull request-urile sunt binevenite — vezi [CONTRIBUTING.md](CONTRIBUTING.md).
