# AXIS Host

Vlastní dev hosting pro FiveM: server, databáze a panel v jednom. Windows 10/11.

## Hostitel
1. Stáhni repozitář (**Code > Download ZIP**) a rozbal ho.
2. Nainstaluj [Tailscale](https://tailscale.com/download) a přihlas se.
3. Spusť `AXIS.bat` a vyber **Hostovat server**. Poprvé se stáhne server a databáze a zeptá se na licenční klíč a tvoje Discord ID.
4. Panel se otevře bez přihlašování. Dej **Start**.
5. V záložce **Přístup** přidej kamaráda mezi adminy (Discord ID, `fivem:123` nebo `license:…`) a ulož.
6. V Tailscale admin konzoli mu nasdílej tenhle počítač (**Share**).

## Druhý hráč
1. Nainstaluj Tailscale a přijmi sdílení.
2. Spusť `AXIS.bat`, vyber **Připojit se na hosting** a zadej Tailscale IP hostitele.
3. Ve hře: **F8** a `connect <IP hostitele>`.
4. Potom **F8** a `panel`. Ukáže se kód, ten opiš do panelu. Hotovo, žádné heslo.

## Kdo se dostane na server
- **Dev time:** jen admini.
- **Whitelist:** admini a lidi v seznamu Whitelist (Discord ID, `fivem:…` nebo `license:…`).
- **Otevřeno:** kdokoliv, kdo se k serveru dostane.

Volbu hostitel / připojit změníš smazáním `runtime/mode.txt`.

**Admin může měnit soubory a databázi na PC hostitele. Přidávej jen lidi, kterým věříš.**
Složku `runtime` nikdy nenahrávej na GitHub (je v ní licenční klíč, účty a databáze).

Stahuje se z oficiálních zdrojů: FXServer (Cfx.re), MariaDB, [oxmysql](https://github.com/CommunityOx/oxmysql), [bob74_ipl](https://github.com/Bob74/bob74_ipl).

## Okno bez horní lišty
Při prvním spuštění se panel zeptá, jestli stáhnout knihovnu Microsoft WebView2 z nuget.org. Když dáš Ne (nebo to nepůjde), otevře se v prohlížeči jako dřív. Uloží se do `%LOCALAPPDATA%\AXIS`.
