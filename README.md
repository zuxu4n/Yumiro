# Yumiro (prototype)

A free, open-source, on-device photo editor for iPhone. Everything runs on the phone: there is no network code at all.

Prototype v0.1. The home screen opens a photo (straight into a tool, if one is picked), the camera or a video. Needs iOS 18.

### Photo editor

Ten tools in three groups: fix and frame (Enhance, Adjust), beauty (Smooth, Retouch, Makeup, Face, Body, Warp), remove and replace (Remove, Background). Every change can be undone and redone, pinch and two-finger drag zoom and move the photo, hold the Compare button to see the original, and Save adds a copy to Photos (add-only permission) with the date taken and camera details but not the location, at full size up to 4032 px on the long side; larger photos are edited and saved at that size, and the app says so when one opens.

- **Enhance**: Real-ESRGAN general-x4v3 (Core ML, 512 px tiles, CPU + GPU). The result is never smaller than the photo and is enlarged up to 4× while it stays within 12.6 MP (4× for a typical selfie, 1× for a 12 MP photo); a photo that needs more than 20 tiles runs on a half-size copy. On faces only the model's small changes are kept (noise cleaning and fine sharpening), so it never redraws them. A Strength slider fades between the photo and the enhanced one, and Enhance can be turned off again (spots removed since are removed again on the photo as it was).
- **Adjust**: crop (Free or a fixed shape, with a frame to drag and resize), turn, flip both ways, straighten, Auto, Filters, brightness, contrast, saturation and warmth (Core Image). Auto looks at the photo once (`AutoTone.swift`): the darkest and brightest half percent set the black and white points (within limits), bright near-grey pixels set a partial white balance, the mid-tones move towards middle grey, deep shadows open and near-white highlights are held back in proportion to how much of the photo is there, and a wide unsharp mask adds local contrast. One tap turns it on at 70, and its slider fades all of it in or out together. Filters are eight colour looks of our own (Soft, Golden, Cool, Film, Vivid, Mono, Rose, Dusk), each a few numbers (contrast, S-curve, fade, saturation, warmth, a shadow tint and a highlight tint) turned into a 32 x 32 x 32 colour table at run time (`Looks.swift`); picking one turns it on at 80, and its slider sets the strength. Filters go on last, over the other light and colour changes.
- **Smooth**: edge-preserving skin smoothing (Metal), limited to a face-skin mask built from Apple Vision landmarks, so eyes, brows, lips and moles stay sharp.
- **Retouch**: per face, in four groups with the same rails as Face. Skin: Blemishes fills small, round, red spots with the clean skin's colour, while freckles, moles and folds mostly stay; Wrinkles lifts soft dark lines to the level of the skin around them, inside the face and away from hair and glasses; Under eyes lifts the area under each lower lid towards the cheeks' brightness and colour; Even tone evens out blotches and redness. Teeth: Whiten. Eyes: Brighten. Hair: six shades of our own (Black, Brown, Copper, Blonde, Rose, Ash) and an amount; the hair is found once per photo by MediaPipe's hair segmenter, and its shadows, middle and shine go to the shade's, so the strands stay; eyes, bare brows and bare skin are left out (`HairColor.swift`; the model is meant for one person facing the camera). All are colour only (Metal). The skin fixes are found once per photo on a small copy (`SkinRepair.swift`) and added at full size, so the skin keeps its own texture.
- **Makeup**: per face, with Retouch's panel and its own Reset all. Lipstick (a rose tint that keeps the lips' shading; teeth stay), Blush (a very soft pink oval on each cheek's apple, kept to the skin), Eyeliner and Eyebrows (deeper and filled in). Eyeliner has three looks of our own: Natural (fine, short flick), Winged (a classic cat eye) and Bold (thick, long wing, with a soft line under the outer lower lid). It's drawn on its own at the photo's resolution (`EyeLiner.swift`): the mesh's upper-lid points are moved onto the lash line found in the photo (hugging the eye, so heavy lashes don't lift it), joined by a smooth curve, and the crisp near-black line grows from a point at the inner corner to its full width over the outer third, then leaves the outer corner as a long wing turned up and out from each eye's own axis to a sharp point. The slider fades it without changing its shape. It never covers the eye, and skips closed, tiny or far-turned eyes and faces wearing glasses, where the lid landmarks land on the frame, all drawn from the face's landmarks.
- **Face**: over 30 sliders in six areas (face, jaw, nose, eyes, mouth, eyebrows), each face with its own values, plus Turn, an oval dragged around the head to turn it. Jaw › Slim and eye size use Apple Vision's 76 landmarks; the rest use MediaPipe Face Mesh V2's 478 landmarks (Vision finds each face, then the mesh runs on an upright 256 px crop of it, twice, as MediaPipe's tracking does). All are local Metal warps.
- **Body**: Waist, Legs and Taller for everyone in the photo, from Apple Vision's body pose (`BodyShape.swift`). People are kept whenever their torso shows: a missing hip is mirrored across the line down from the shoulders, and with no hips at all the waist is estimated down the torso from the shoulders; if Vision finds nobody on the whole photo it looks again around each face. Each slider says when its part isn't in the photo (Waist needs the waist in frame, Legs a thigh, Taller real hips and legs). Waist and Legs are squeezes across the body above the hips and across each thigh and calf; Taller stretches the rows from the hips to the feet, most at the knees, and presses the floor below the feet together to make room, so the photo keeps its size (it says so when there's no floor to use). All are local Metal warps, done before the Face warp.
- **Warp**: drag on a face to push it by hand, with a brush size and strength; the pushes stay under the Face sliders.
- **Remove**: Spot: tap a spot to remove it (LaMa big-lama at 512 px, CPU + GPU; the Neural Engine compile takes minutes for this model). People: tap a person to outline them (Apple's on-device person instance cutout, split between faces when Vision joins people who touch), tap again to remove. Brush and Erase paint the selection; Add shadow adds the dark area joined to its lower half. Removal works on a crop around each area with LaMa's 1024 function (about a third of full size for a standing person on a 12 MP photo, instead of a sixth), then the fill's finest detail is replaced by patches of the surrounding background's own grain (`ObjectRemoval.swift`).
- **Background**: blur what's behind the people like a lens (Metal, with the background filled in behind them so their colours don't glow), or remove it: see-through (saved as PNG), white or black. Brush and Erase fix the people's outline by hand.

### Camera and video

- **Camera**: films with Smooth, Retouch and the face shape drawn live on every frame (faces tracked from frame to frame, the same Metal kernels as the editor), front or back camera, with sound. Hold the picture to compare.
- **Video**: a video from Photos, edited with the photo editor's own panels. Face has every slider except Turn; Retouch has Smooth, which is for every face, and Whiten teeth, Brighten eyes and Even tone. With several faces (up to three at a time) each has its own values, as on photos: tap a face to pick it. `FaceRoster.swift` keeps the values with the same person through cuts, jumps and loops and in the saved video, by the colours at the mesh points in view, evened out for the light; nothing about a face is stored. A face seen before any two were together counts as the first person; Adjust has everything but the Free crop. Auto looks at frames from all along the video once, leaving out near-black ones, and makes the same change on every frame, so it doesn't flicker. With Face or Retouch open, the photo editor's two thin lines follow each face, blue on the picked one and white on the others; they're drawn over the player, never into the saved video. Pinch and two-finger drag zoom and move the video as on photos (`CanvasZoom.swift`), playing or paused; this is only for looking, and the saved video keeps its full frame. A strip of the video's frames under the picture shows where it is; drag or tap it to go to a moment, with the look drawn on each frame along the way. Saves a new HEVC copy with its sound to Photos, at the video's own size up to 4K, with its date, place and camera details; an HDR video is saved as an ordinary one.

### Timings

Each tool's time and memory use is appended to `Documents/timings.json` in the app container, and the camera's frame rate to `Documents/camera_timings.json` (the last 5,000 entries of each), for collection over USB. Test builds launched with the argument `EnhanceBench` or `RemoveBench` time Enhance or removal on the phone (see `EnhanceBench.swift` and `EditorModel+Remove.swift`).

## Clean room

Everything here is written from scratch. No code, models, presets or assets come from Facetune, Remini, Photoroom, Meitu or BeautyPlus. A study of those apps only informed which features to build and the quality bar; none of it is in this repository.

## Models

| File | Source | Licence | Notes |
|---|---|---|---|
| `PhotoStudio/Models/RealESRGANGeneralX4.mlpackage` | xinntao/Real-ESRGAN `realesr-general-x4v3.pth` | BSD-3-Clause | Converted with coremltools 9, FP16 (`tools/models/esrgan.py`) |
| `PhotoStudio/Models/LamaInpaint.mlpackage` | advimman/lama `big-lama` | Apache-2.0 (check the weights' terms before shipping) | FP16, with BatchNorm folded to scale and shift (raw FP16 BatchNorm overflows). One multifunction package: `main` at 512 and `lama1024`, sharing one copy of the weights (`tools/models/lama.py`). Needs iOS 18. |
| `PhotoStudio/Models/HairSegmenter.mlpackage` | Google MediaPipe `hair_segmenter.tflite` (float32) | Apache-2.0 (model card: "Licensed under Apache License, Version 2.0") | Converted without TensorFlow by `tools/models/hair.py` (TFLite graph run in PyTorch, its custom pooling, unpooling and transposed-convolution ops rebuilt from standard ones, coremltools 9, FP16); the hair mask agrees with the original on 99.9% of pixels. 512 x 512 input. |
| `PhotoStudio/Models/FaceMesh.mlpackage` | Google MediaPipe `face_landmarker.task` (float16/1), its `face_landmarks_detector.tflite` (Face Mesh V2) | Apache-2.0 (model card: "Licensed under Apache License, Version 2.0") | Converted without TensorFlow by `tools/models/facemesh.py` (reads the TFLite file, runs its graph in PyTorch, coremltools 9, FP16); landmarks within 0.1 px of the original. The bundle's BlazeFace detector and blendshape model aren't used. |

The models are not committed to git (LaMa is about 100 MB). Make them on a Mac with Python 3.12:

```sh
python3 -m venv .venv && .venv/bin/pip install -r tools/models/requirements.txt
PYTHON=.venv/bin/python tools/make_models.sh path/to/any-photo.jpg
```

This downloads the original weights from their authors (about 371 MB, each checked against a SHA-256), converts them and writes the four packages to `PhotoStudio/Models`. The photo is optional: with it, each converted model is compared with the original PyTorch model on a crop of it and the PSNR is printed. LaMa takes the longest, several minutes.

## Build

Put your Apple team ID in `Local.xcconfig` (git ignores it; see `Signing.xcconfig`), then build. `DEVELOPER_DIR` picks Xcode without changing `xcode-select`:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project PhotoStudio.xcodeproj -scheme PhotoStudio -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates build
```

The shared scheme runs Release with the debugger off: so it runs at full speed on the phone. Metal kernels are compiled on the device at first use (`ShaderSource.swift`), so Xcode's optional Metal Toolchain isn't needed.

See [TESTING.md](TESTING.md) for regression tests and device checks.

`tools/install_variant.sh a` builds the branch `ui-a` and installs it as "Yumiro", with its own bundle ID (`com.zuxu4n.photostudio.a`), so it doesn't replace a build of `main` on the phone.
