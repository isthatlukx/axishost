# AXIS Host

Vlastní dev hosting pro FiveM: server, databáze a panel v jednom. Windows 10/11.

## Hostitel
1. Stáhni repozitář (**Code > Download ZIP**) a rozbal ho.
2. Nainstaluj [Tailscale](https://tailscale.com/download) a přihlas se.
3. Spusť `AXIS.bat` a vyber **Hostovat server**. Poprvé se stáhne server a databáze a zeptá se na licenční klíč a tvoje Discord ID.
4. Panel se otevře rovnou. Dej **Start**.
5. V Tailscale admin konzoli nasdílej tenhle počítač kamarádovi (**Share**) a pošli mu svoji Tailscale IP (začíná `100.`).
6. Když se bude připojovat, vyskočí ti v panelu **Povolit / Odmítnout**.

## Připojení k hostingu
1. Nainstaluj Tailscale a přijmi sdílení.
2. Spusť `AXIS.bat`, vyber **Připojit se k hostingu** a zadej IP hostitele.
3. Napiš jméno a dej **Požádat o přístup**. Po potvrzení si tě panel pamatuje.

V panelu pak můžeš server zapínat a vypínat, vidíš konzoli a chyby a v záložce **Soubory** nahráváš skripty (i celé složky přetažením). Po nahrání dej **Restart** daného resource.

## Kdo se dostane do hry
- **Dev time:** jen admini.
- **Whitelist:** admini a lidi ve Whitelistu (Discord ID, `fivem:…` nebo `license:…`).
- **Otevřeno všem:** kdokoliv.

Hráči mimo Tailscale potřebují, aby hostitel na routeru otevřel port **30120** (TCP i UDP). Panel (port 40150) ven nikdy neotvírej.

## Discord přihlášení (nepovinné)
Na [discord.com/developers](https://discord.com/developers/applications) vytvoř aplikaci, v **OAuth2** přidej do Redirects `http://<Tailscale IP hostitele>:40150/` a **Client ID** vlož v panelu do **Přístup**. Přihlásit se tak můžou ti, kdo jsou mezi adminy.

Volbu hostitel / připojit změníš smazáním `runtime/mode.txt`.

**Kdo má přístup do panelu, může měnit soubory a databázi na PC hostitele. Povol jen lidi, kterým věříš.**
Složku `runtime` nikdy nenahrávej na GitHub (je v ní licenční klíč a databáze).

Stahuje se z oficiálních zdrojů: FXServer (Cfx.re), MariaDB, [oxmysql](https://github.com/CommunityOx/oxmysql), [bob74_ipl](https://github.com/Bob74/bob74_ipl).

## Okno bez horní lišty
Při prvním spuštění se panel zeptá, jestli stáhnout knihovnu Microsoft WebView2 z nuget.org. Když dáš Ne (nebo to nepůjde), otevře se v prohlížeči jako dřív. Uloží se do `%LOCALAPPDATA%\AXIS`.
