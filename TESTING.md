# Regression checks

On a Mac with Xcode, open `PhotoStudio.xcodeproj`, select an iPhone simulator with iOS 18 or later, and run Product > Test. The shared PhotoStudio scheme includes PhotoStudioTests. These tests use a small generated photo and do not require downloaded model weights.

For the command line, choose an available simulator ID from `xcrun simctl list devices available`, then run:

```sh
xcodebuild -project PhotoStudio.xcodeproj -scheme PhotoStudio -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" test
```

The automated cases cover automatic smoothing and undo/redo, photo closure invalidating background work and releasing state, overlapping edit operations, and independent export settings.

Check these device flows with the converted models installed:

- Open a photo directly in Smooth. Close must ask about unsaved edits; Undo restores Strength to zero, and Redo restores the default.
- Start finding people in Background, close the photo before it finishes, then open another photo. The old cutout must never appear on the new photo. Repeat after painting a background correction.
- While saving or enhancing a photo, attempt to move sliders and paint. The operation must finish with the settings selected before it began.
- On a fresh camera permission prompt, dismiss the camera before responding. Granting permission afterward must not start capture. Open it again and confirm it still works.
- Pause a video and move Brightness and a Face slider, then hold the video to compare. The paused frame must change each time and stay on the same moment.
- Open a video with a face. Two cyan lines must follow the face while it plays, stay when it is paused and when it loops, dim while a Face slider or hold to compare is held, go away in Adjust, and never appear in the saved video. Pause, move one Face slider once: the face must change straight away.
- On a video with a face, try a slider in each Face part, at both ends, while it plays and while paused. The face must change straight away and not shimmer. Turn on Auto and a look: the colours must match the same edit on a photo, stay steady as the video plays, and be in the saved video. Try one that fades up from black.
- Pinch a video, playing and paused, up to 8×, and drag it with one and two fingers. The point under the fingers must stay there, the picture must not cover the bar above or the strip below, and the face lines must stay on the face at the same width. Starting a pinch must not flash the original; holding still must still compare, zoomed or not. Tap the zoom button: the whole video comes back. Repeat the pinch, drag, hold and zoom button on a photo, as both editors share the zoom. A video saved while zoomed must not be cropped.
- On a video with two or more people, tap each face: its lines turn blue, the others' white, the footer says which face it is, and the sliders show and change that face only (Smooth changes everyone). Give each a different slider, then play through: the values must stay with the same person after a cut, when they swap places, turn away and back, cross in front of each other or leave and return. Check it zoomed in, after a scrub, with Flip on, and in the saved video. Quick taps must not flash the original.
- Drag along a video's frame strip, slowly and fast, to both ends. The picture, time and face lines must keep up, the video must stay paused where the finger lifts, and Play must carry on from there. Try a 4K and a long video, and VoiceOver's swipe up and down on Video position.
- Change a video's crop and quarter turn rapidly while paused, then save immediately. Preview and export must use the final crop and orientation. Hold to compare, then tap Save with another finger; the exported video must retain its effects.
- Deny Photos access and try saving a video. The app should report the permission issue without exporting a temporary movie. Retry after granting access in Settings.

Swift syntax and Xcode project structure can be inspected on Windows. Building, running XCTest, and checking camera, Metal and Photos behavior require Xcode and an Apple device or simulator.
