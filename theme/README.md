# Home cinema theme for Jellyfin 12.4

`netflix.css` makes the Jellyfin web interface look like a streaming app.
It is an original design. It does not use the Netflix logo, name or font.

![Home screen on a computer](screenshots/01-home-desktop-modern.png)

## What it changes

- Near-black background and a red accent colour.
- Bold headings and rounded posters without borders.
- Posters grow a little when the mouse is over them.
- A thick white ring shows where you are when you use a TV remote or keyboard.
- A header that is see-through at the top of the page and solid after you scroll.
- A large backdrop with a dark fade on movie and show pages.
- A white Play button, red progress bars and a cleaner sign-in page.

It does not add new features, rows or buttons, and it hides nothing.
The file needs no internet: no downloaded fonts or pictures.

## How to apply it

**Automatic:** `scripts/03-configure-jellyfin.ps1` uploads the file for you.
If there is already other custom CSS, the script saves a copy first. Running the
script again replaces your edits on the server, so edit `netflix.css` itself, or
run the script with `-SkipTheme`.

**By hand:**

1. Sign in as an administrator.
2. Open your user menu, then **Dashboard > Branding**.
3. Copy the whole content of `netflix.css` into **Custom CSS code**.
4. Click **Save**, then reload the page (on a TV, close and reopen the app).

## Change the colours

The settings are at the top of `netflix.css`.

```css
--nf-accent: #e50914;          /* red accent */
--nf-accent-rgb: 229 9 20;     /* the same colour as "R G B" numbers */
```

Change **both** lines. For example, for green: `#1db954` and `29 185 84`.
You can also change the background (`--nf-bg`), the corner size (`--nf-radius`)
and the zoom (`--nf-zoom`). Then apply the file again.

## How to remove it

Open **Dashboard > Branding**, empty the **Custom CSS code** box and save.

One device only can also switch it off: **Settings > Display >
Disable server-provided custom CSS code**.

## Where you will see it

| Device | Theme applies? |
|---|---|
| Web browser on a computer | Yes |
| iPhone and iPad (Safari) | Yes |
| LG TV (the Jellyfin webOS app) | Yes (see "Known limitations") |
| Android TV app | No. It is a native app and ignores custom CSS. |
| Administrator Dashboard | No. Jellyfin keeps its own style there. |

## Settings worth changing by hand

These are Jellyfin's own settings, found in the user menu under **Settings**.

**Settings > Display**

- **Backdrops**: switch it **on**, above all on the TV. This puts the large
  picture behind movie and show pages. It is off by default, and you set it on
  each device. Without it the TV movie page has a plain dark background.
- **Details Banner**: leave it on (the default). It is the backdrop on phones
  and computers.
- **Theme**: keep **Dark**. Light themes are not tested.

**Settings > Home**

Set the order of the "Home screen section" lists. A streaming-app order is:
1. Continue Watching, 2. Next Up, 3. Recently Added Media, 4. My Media.

## Known limitations

- **Not tested on a real LG TV, iPhone or iPad.** It was tested with Jellyfin
  12.4.0 in Chromium, which imitated their screen sizes and touch input. Safari
  and the webOS browser can behave differently.
- Very old LG TVs have old browsers. Some effects may be missing there.
- The iPhone notch and home bar areas could not be simulated. The theme does not
  change Jellyfin's spacing for them.
- The home screen has no large "hero" banner. CSS cannot add one.
- The posters and pictures come from your library. Films without artwork show a
  grey card.
- A Jellyfin update can rename parts of the page. Check the look after updates.
  The parts most likely to break are marked "fragile" in the CSS.

## Optional add-ons (not tested)

Some community plugins add a hero banner (Media Bar) or more home rows (Home
Screen Sections). They are **optional and have not been verified on 12.4**. They
are not part of this theme, and they only work in web-based clients.

## Credits and licence

The CSS was written from scratch for this kit, using the page structure of
Jellyfin's own web client. No code was copied from other themes, so there are no
third-party theme licences to follow.

Netflix is a trademark of Netflix, Inc. This project is not connected to it.

## Screenshots

The posters in these pictures are generated test artwork.

| File | Shows |
|---|---|
| `01-home-desktop-modern.png` | Home, computer |
| `02-home-tv-legacy-focus.png` | Home, TV layout, with the remote focus ring |
| `03-detail-desktop.png` | Movie page, computer |
| `04-library-grid.png` | Movie library |
| `05-iphone-home.png` | Home, iPhone size |
| `06-iphone-detail.png` | Movie page, iPhone size |
| `07-login.png` | Sign-in page |
| `08-detail-tv-backdrops.png` | Movie page, TV, with Backdrops on |
