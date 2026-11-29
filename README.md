# Julönskelistan

Theodors och Thildes önskelista. Statisk sida (GitHub Pages) mot ett gratisprojekt i Supabase.

- **Barnlänk:** sidan utan något efter `#`. Visar önskningar och låter barnen lägga till nya. Inga priser, ingen status, inget om vem som köpt.
- **Vuxenlänk:** sidan med `#vuxen=<familjekod>`. Bocka av, skriv vem som köpt, ändra pris, ta bort.

Familjekoden finns bara som saltad hash i databasen. Tabellerna ligger i ett schema som inte exponeras; allt går via funktionerna i `supabase/schema.sql`.
Den publika nyckeln i `index.html` är en publishable key och får ligga öppet – den ger bara tillgång till de funktionerna.

`.github/workflows/keepalive.yml` pingar databasen en gång per dygn så att gratisprojektet inte pausas.

## Tre länkar
- **Föräldralänk** (`#vuxen=<föräldrakod>`): ser allt, även vem som köpt vad. Inställningar för barn och länkar.
- **Släktlänk** (`#vuxen=<släktkod>`): köpta saker försvinner för alla utom den som köpt (känns igen per enhet). Ingen ser vem som köpt.
- **Barnlänk**: bara önskningarna.

Databasändringar ligger i `supabase/migrering-*.sql`. Koderna sätts separat och finns aldrig i repot.
