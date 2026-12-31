<img src="docs/assets/icon.svg" width="64" height="64" alt="">

# Blood of Duty

A five-a-side first-person shooter where everyone is made of blood and every gun is loaded with body parts. It runs in the browser with WebGPU, and the game is written in [Blood](https://blood-lang.org/).

**[Play it](https://nearbycoder.github.io/blood-of-duty/play/)** or see [the front page](https://nearbycoder.github.io/blood-of-duty/).

![A soldier in dark kit aiming a rifle, half the skin of the face shot away to the muscle](docs/assets/arterial.webp)

You need a computer with a controller or a mouse and keyboard, and a browser with WebGPU.

## What is in it

- Bots on both squads: Arterial (dark kit, yours) against Venous (pale kit). First to 60 wins, or whoever leads after eight minutes.
- The Knuckler fires finger bones, the Optic Nerve fires eyeballs that bounce, and the Aorta Cannon lobs hearts that burst.
- Blood bags to slap people with, throw, or pick up for health. Take five in one life and you can call sixteen of them out of the sky.
- Soldiers have skin until you shoot it off. Every hit opens a hole that spreads, down to the muscle and teeth.
- Soldiers lose arms, legs and heads, get cut in half by the scattergun, and stay where they fall.
- Every minute or so it rains blood.

| Key | Does | Key | Does |
| --- | --- | --- | --- |
| WASD | Move | R | Reload |
| Shift | Sprint | V | Slap with a blood bag |
| Space | Jump | G | Throw a blood bag |
| C | Crouch | F | Transfusion |
| Click | Fire | 1 2 3 | Choose gun |
| Right click | Aim | Esc | Pause |

Or plug in a controller and press any button. It works in the menus too, and the prompts match the buttons in your hands.

| Xbox | PlayStation | Does |
| --- | --- | --- |
| Left stick, click | Left stick, L3 | Move, sprint |
| Right stick, click | Right stick, R3 | Look, slap |
| RT, LT | R2, L2 | Fire, aim |
| LB, RB | L1, R1 | Slap, throw a blood bag |
| A, B, X, Y | Cross, Circle, Square, Triangle | Jump, crouch, reload, switch gun |
| D-pad up | D-pad up | Transfusion |
| Menu | Options | Pause |

If the buttons are wrong for your controller, open Controls in the menu and choose "Set them up".

## How it is built

Everything that makes it a game is Blood, compiled to one WebAssembly module with no imports: rules, physics, bots, poses, the arena's geometry, the HUD, the lights and camera, and the sound synthesis. There are no model, texture or audio files.

The renderer works out its materials and its lighting when it starts. It draws normal, roughness and cavity maps for each surface, then photographs the arena into a high dynamic range cube map, once dry and once in the blood rain, and lights everything with it. Each frame adds soft and contact shadows, ambient occlusion, light through the wet air, screen-space reflections, temporal anti-aliasing, motion blur, bloom, automatic exposure and film-like tone mapping. Motion blur can be turned off in the menu.

Most of that is paid for by drawing less. Far fewer pixels get shaded than end up on screen, and successive frames, each seen through a slightly different part of a pixel, are laid over one another to fill in the rest. Things out of sight are skipped, small things get simpler meshes, and the map's own shadows are drawn once. The Graphics slider in the settings has five levels, from faster to prettier. Left to itself, the game times a few frames while it loads, picks a level, and keeps adjusting it as you play.

The loading screen is a scene of its own, in [`filling.js`](docs/play/filling.js). Each of its five blood bags is one real stage of loading.

On a desktop with WebGPU the front page is the game too: `src/show.blood` lets the page post soldiers, shoot them and change the weather. Other browsers get a recording, or a still if they ask for less motion.

Two parts are not Blood, because a browser needs them in its own languages. The shaders are WGSL, and a small JavaScript host uploads what the module produces, plays its samples and passes input back. The dripping title is a third small shader in `docs/play/ooze.js`.

| Path | Holds |
| --- | --- |
| `src/game.blood`, `src/bots.blood` | Rules, movement, projectiles, bots |
| `src/carnage.blood` | Severed limbs, toppling bodies, blood mist |
| `src/world.blood` | The map, collision, ray casts, path finding |
| `src/arms.blood` | The guns |
| `src/scene.blood`, `src/hud.blood` | Soldiers, props, first-person hands, HUD |
| `src/show.blood` | The way the front page stages its scenes |
| `src/synth.blood` | Every sound |
| `src/web.blood` | What the module exports to the page |
| `docs/play/` | The host page, WebGPU renderer, controller support, shaders and built module |
| `docs/show/` | The live scenes on the front page |
| `docs/` | The front page, served by GitHub Pages |

## Working on it

You need Blood 0.0.28, plus LLVM's `clang` and `wasm-ld` for the WebAssembly target. On macOS: `brew install llvm lld`.

`package.blood` pins the version. Any recent `blood` switches to it by itself once it is installed (`blood toolchain install 0.0.28`), and `build.sh` refuses to build with another.

```sh
blood test --release                     # run the tests; one plays a whole match, which is slow without --release
./build.sh                               # rebuild docs/play/game.wasm
python3 -m http.server -d docs 8000      # then open http://localhost:8000
```

## Credits

Type is [Archivo](docs/assets/archivo-LICENSE.txt), under the SIL Open Font License.

Blood of Duty is an independent project. It is not affiliated with or endorsed by Activision or the makers of Call of Duty, and uses none of their work.

Created in [T3 Code](https://t3.codes).
