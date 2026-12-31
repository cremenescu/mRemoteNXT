# mRemoteNXT

> English: see [README.md](README.md)

[![Downloads](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=downloads&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases)
[![Latest release](https://img.shields.io/github/v/release/cremenescu/mRemoteNXT?label=latest&color=blue)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Downloads of latest](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/latest/total?label=downloads%40latest&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Stars](https://img.shields.io/github/stars/cremenescu/mRemoteNXT?label=stars&color=yellow)](https://github.com/cremenescu/mRemoteNXT/stargazers)
[![Forks](https://img.shields.io/github/forks/cremenescu/mRemoteNXT?label=forks&color=lightgrey)](https://github.com/cremenescu/mRemoteNXT/forks)
[![License](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)](LICENSE)
[![Reddit](https://img.shields.io/badge/reddit-r%2FmRemoteNXT-ff4500)](https://www.reddit.com/r/mRemoteNXT/)

Client multi-protocol pentru macOS (SSH, RDP, VNC, Telnet, SFTP, HTTP/HTTPS), cu
import nativ al fisierelor `confCons.xml` din **mRemoteNG**.

Scris ca alternativa nativa Mac pentru cei care folosesc mRemoteNG pe Windows
si nu vor sa renunte la arborele de conexiuni, parolele criptate si layout-ul
cu tab-uri si paneluri.

> Status: **beta**. Functional zilnic pe ~700 conexiuni reale, dar sunt
> features lipsa si bug-uri care apar pe configuri exotice. Vezi
> [Coming from mRemoteNG](docs/Coming-from-mRemoteNG.md) (in engleza).
>
> **Urmeaza 1.0**: 0.99.0-beta a iesit, iar dupa ea vine un release candidate.
> Planul, calendarul si cum poti ajuta sunt in
> [The road to mRemoteNXT 1.0](https://github.com/cremenescu/mRemoteNXT/discussions/56) (in engleza).
>
> **Ce promite 1.0**: de atunci incolo, un update nu te costa niciodata datele.
> mRemoteNXT citeste si scrie `confCons.xml` fara sa piarda nimic, iar
> conexiunile si setarile trec prin orice update fara sa faci ceva de mana. O
> schimbare care ar strica asta ar fi 2.0.

## Descarcari

<!-- downloads:start -->

| Versiune | Publicata | Descarcari |
|---|---|---|
| **v0.99.0-beta** (ultima) | 2026-12-31 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.99.0-beta/total?label=v0.99.0&color=44cc11) |
| v0.10.0-beta | 2026-12-04 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.10.0-beta/total?label=v0.10.0&color=44cc11) |
| v0.9.1-beta | 2026-11-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.1-beta/total?label=v0.9.1&color=44cc11) |
| v0.9.0-beta | 2026-11-24 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.0-beta/total?label=v0.9.0&color=44cc11) |
| v0.8.15-alpha | 2026-10-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.15-alpha/total?label=v0.8.15&color=44cc11) |
| v0.8.14-alpha | 2026-10-07 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.14-alpha/total?label=v0.8.14&color=44cc11) |
| **Toate versiunile** | | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=total&color=44cc11) |

<!-- downloads:end -->

## Capturi de ecran

![Fereastra principala: arborele de conexiuni si un tab SSH deschis](examples/screenshots/screenshot-hero.png)

<details>
<summary>Alte capturi</summary>

![Spatiul de lucru gol, cand nu e nicio conexiune deschisa](examples/screenshots/screenshot-main.png)

![Settings, pagina Appearance](examples/screenshots/screenshot-settings.png)

</details>

Datele din capturi sunt fisierul demo
[`examples/demo-config.xml`](examples/demo-config.xml), cu adrese de documentatie IANA, fara hosturi reale.

## Documentatie

Ghidul complet e in [`docs/`](docs/Home.md), aratat si in
[Wiki](https://github.com/cremenescu/mRemoteNXT/wiki), in engleza: fiecare
protocol, editorul de conexiuni, credentialele si 1Password, setarile,
scurtaturile, problemele frecvente, ce difera fata de mRemoteNG si cum e
organizat codul.

Pe scurt: deschide `confCons.xml` asa cum e (schemele 2.6-2.9, cu arborele de
foldere, mostenirea, panelurile si parolele criptate) si il salveaza inapoi
cum il scrie mRemoteNG, deci acelasi fisier merge pe Windows si pe Mac. SSH,
Telnet si SFTP ruleaza in tab-uri, RDP pe FreeRDP, VNC pe LibVNCClient,
interfetele web in WebKit. Interfata e in engleza, ceha, franceza, poloneza,
portugheza braziliana, romana si turca.

## Instalare

Cere macOS 26 (Tahoe) sau mai nou, pe Apple silicon.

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

> [!IMPORTANT]
> **Folosesti un tool de AI? Testeaza schimbarea inainte sa deschizi un pull request.**
> Compileaza aplicatia, ruleaz-o pe un Mac real, incearca schimbarea asa cum va fi folosita
> si citeste fiecare linie scrisa de tool. Folosesc mRemoteNXT zilnic in productie, iar din
> mai 2026 mi-a luat aproximativ 115 ore, din care aproximativ 35 au insemnat testarea
> fiecarui build pe Mac-urile mele, pe servere reale. Un pull request pe care nu l-a rulat
> nimeni consuma timp de CI, tokeni si putere de calcul, plus ore din timpul meu pentru
> verificare. Regulile sunt in [CONTRIBUTING.md](CONTRIBUTING.md#pull-requests-written-with-ai-tools),
> iar ghidul complet in [Writing code with AI](docs/Writing-Code-with-AI.md), ambele in engleza.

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

- [@mazycz](https://github.com/mazycz) — localizare in ceha, verificarea
  certificatelor serverelor RDP, reconectarea unui tab cand serverul lui
  revine, Quick Connect, trecerea la tabul deja deschis al unei conexiuni, ce
  face fiecare tasta Command in RDP, tastele de functii si de navigare trimise
  dupa pozitie in RDP, iconitele conexiunilor clare la orice marime, si
  reparatii pentru mai multe fisiere `.rdp` deschise la rand, motivul aratat
  cand reporneste un server si Option+sageata in terminal.
- [@LeMarchini](https://github.com/LeMarchini) — localizare portugheza braziliana.
- [@emircankavas](https://github.com/emircankavas) — localizare turceasca, si
  cele doua raportari de tastatura din spatele lui 0.8.6 si 0.8.9, care au
  reparat Option/AltGr pentru orice aranjament, nu doar pentru turca.
- [@vurmil](https://github.com/vurmil) — localizare poloneza, actiunea de
  duplicare conexiune/folder, fix-ul pentru context menu pe zona goala
  din sidebar, si guide lines clasice in arbore + badge pe conexiunile active.

Pull request-urile sunt binevenite — vezi [CONTRIBUTING.md](CONTRIBUTING.md).
