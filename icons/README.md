# Alternate icons

Each `NAME.png` here becomes an alternate icon in Appearance > App icon. Both the IPA and tweaked simulator
builds run `scripts/add-icons.sh` to scale the images for iPhone and iPad and register them in Spotify's
`Info.plist`. The default icon stays unchanged.

- Square, 1024 × 1024, no transparency.
- `NAME` is letters, digits, `_` and `-`. An `_` shows as a space in the list.

`Retrine.png` is drawn by `source/reeded-light.html` (the idea is in `source/reeded-light.md`). Open the
page to try other seeds and settings, or render one headless at 1024 × 1024:

    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
      --window-size=1024,1024 --virtual-time-budget=60000 --screenshot=icons/Retrine.png \
      "file://$PWD/icons/source/reeded-light.html?render=1&seed=7"

These `Retrine_*.png` variants are the same glass over other light, rendered the same way with `&palette=` (three hex
colors, no `#`) and a seed:

| Icon | Query |
|---|---|
| `Retrine_Glacier.png` | `seed=7&palette=3ab8ff,5b4dff,7ef0ff` |
| `Retrine_Emerald.png` | `seed=7&palette=1ed760,0f8f6e,b8ff5c` |
| `Retrine_Ember.png` | `seed=11&palette=ff6a1a,ff2d55,ffc93d` |
| `Retrine_Twilight.png` | `seed=3&palette=b36bff,ff4fd8,4d7cff` |

The following icons were not drawn by that page; they were generated with OpenAI gpt-image-2 and scaled to
1024 × 1024 (opaque RGB, no alpha):

| Icon | Description |
|---|---|
| `Retrine_Smoke.png` | Smoked-glass play triangle with three lyric lines on black |
| `Retrine_Monochrome.png` | High-contrast monochrome silver/white frosted-glass play triangle with three lyric lines on black |
| `Retrine_Ivory.png` | Light-mode warm ivory background with dark-graphite smoked-glass play triangle and three lyric lines |
| `Retrine_Crimson.png` | Deep obsidian-burgundy background with ruby crimson liquid-glass play triangle and warm-white lyric lines |
| `Retrine_Cobalt.png` | Deep midnight-blue background with sapphire cobalt-blue liquid-glass play triangle and ice-white lyric lines |
| `Spotify_Monochrome.png` | Minimal matte white circle with black three-bar soundwave on pure black |
| `Spotify_Liquid_Glass.png` | Translucent frosted liquid-glass orb with emerald-green refraction and etched soundwave on charcoal-black |
| `Spotify_Midnight.png` | Deep midnight navy-black background with softly glowing mint-emerald soundwave disc |
| `Spotify_Inverted.png` | Full-bleed Spotify green (`#1ED760`) background with matte black three-bar soundwave |

## EeveeSpotify Reincarnated

These 33 icons come from [SideloadLabs/EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated/tree/93269d05c4daf792194bb6982acaf228b4a44129/Assets/AppIcon/sources)
(GPL-3.0). They were renamed for the app icon picker and normalized to 1024 × 1024 RGB PNGs.
Transparent areas were composited over black or a solid color matched to the artwork.

| Upstream file | Retrine file |
|---|---|
| `Asta_Liebe(Green).png` | `Asta_Liebe_Green.png` |
| `Asta_Liebe(Red).png` | `Asta_Liebe_Red.png` |
| `EeveeCustom.png` | `Eevee_Custom.png` |
| `EeveeSpotifyAnime.png` | `Eevee_Spotify_Anime.png` |
| `Eevify.png` | `Eevify.png` |
| `EvilSpotify.png` | `Evil_Spotify.png` |
| `EvilSpotifyDisco.png` | `Evil_Spotify_Disco.png` |
| `Goldify.png` | `Goldify.png` |
| `Greenify.png` | `Greenify.png` |
| `HelloKittify.png` | `Hello_Kittify.png` |
| `MikuSpotify.png` | `Miku_Spotify.png` |
| `Pinkly.png` | `Pinkly.png` |
| `SmallvilleSpotify.png` | `Smallville_Spotify.png` |
| `Spotify2012.png` | `Spotify_2012.png` |
| `SpotifyBlueDiamond.png` | `Spotify_Blue_Diamond.png` |
| `SpotifyDarkBlue.png` | `Spotify_Dark_Blue.png` |
| `SpotifyDeepGreen.png` | `Spotify_Deep_Green.png` |
| `SpotifyFrieren.png` | `Spotify_Frieren.png` |
| `SpotifyGloss.png` | `Spotify_Gloss.png` |
| `SpotifyJuicy.png` | `Spotify_Juicy.png` |
| `SpotifyLight.png` | `Spotify_Light.png` |
| `SpotifyMiku.png` | `Spotify_Miku.png` |
| `SpotifyMonochrome.png` | `Eevee_Spotify_Monochrome.png` |
| `SpotifyPink.png` | `Spotify_Pink.png` |
| `SpotifyPlatinum.png` | `Spotify_Platinum.png` |
| `SpotifyPurpleNeon.png` | `Spotify_Purple_Neon.png` |
| `SpotifyScrible.png` | `Spotify_Scribble.png` |
| `SpotifyTennis.png` | `Spotify_Tennis.png` |
| `SpotifyToys.png` | `Spotify_Toys.png` |
| `SupermanSpotify.png` | `Superman_Spotify.png` |
| `SupermanSpotify2.png` | `Superman_Spotify_2.png` |
| `Supermanify.png` | `Supermanify.png` |
| `zxcvbn.png` | `Spotify_Cat.png` |

`SpotifyDisco.png` is a 152 × 152 framed rendering of the green disco ball already in
`20th_Anniversary.png`. `Assets/AppIcon/zxcvbnz@3x.png` shows the same cat and phone as
`zxcvbn.png`. Neither duplicate is included.
