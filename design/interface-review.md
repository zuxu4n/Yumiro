# Yumiro A interface review

Run on 2026-11-13 with the better-interface skill from github.com/jakubkrehel/skills (MIT, commit a72290d). The rules are written for the web, so they were applied in iOS terms:
- accessible names mean VoiceOver labels, values and traits;
- keyboard means VoiceOver and Full Keyboard Access;
- prefers-reduced-motion means Reduce Motion;
- 320 px and 200% zoom mean the narrowest supported iPhone (375 pt, iPhone SE) and the largest Dynamic Type sizes;
- contrast is checked in light and dark and with Increase Contrast.

DESIGN.md and the design/ handoffs settled matters of taste. A fix that would change an approved look was not applied and is listed as a suggestion.

## Scope and coverage

**Scope:** branch ui-a, including the unpushed Liner and Body commits.
- **Covered end to end:** the photo flow. Home (Quick start), picking a photo, the editor's top bar, canvas and Compare/Fit controls, the tool bar, every tool panel (Enhance, Adjust, Smooth, Retouch, Face, Body, Warp, Heal, Background), their no-face, no-person, busy and error states, and Save.
- **Welcome and About:** reviewed in code. Welcome was also rendered.
- **Camera and Video:** reviewed in code only. The simulator has no camera and plays video as black, so they are not rendered.
- **Not in scope:** RTL, since the app ships in English only.

**Stack:** SwiftUI on iOS 18 and later. Styling uses system semantic colours and materials, the `Space` spacing steps, and the shared components in Theme.swift and ContentView.swift (`FaceControlLayout`, `adjustmentValueBadge`, `adjustmentResetControl`, `HintText`, `ValueSlider`).

**Convention documents found:** DESIGN.md (design A handoff), design/*.md handoffs, README.md and TESTING.md. There is no CONTRIBUTING, AGENTS or coding-standards document.

| Domain | Evidence inspected | Result |
| --- | --- | --- |
| Accessibility | Every `Button`, gesture and `accessibility*` modifier in ContentView, Adjustments, Theme, HomeView, CameraView and VideoEditView; all `withAnimation` and `.animation` calls; drag gestures; Dynamic Type caps; simulator renders at the largest accessibility size | 4 findings (3 fixed, 1 partly fixed) |
| Layout | Simulator renders of every tool panel at 375 pt in light, dark and AX5; rail overflow fades; panel heights | 1 finding (fixed) |
| Writing | Every user-facing error, info and hint string (grep of `error =`, `info =`, `message =`, `HintText`), the alert, and button labels | 2 findings (1 fixed, 1 suggestion) |
| Typography | `HintText` and rail and footer text styles, `lineLimit` and `fixedSize` use, monospaced digits on value badges, Dynamic Type behaviour | Clear (truncation is reported under Layout, Dynamic Type under Accessibility) |
| Colors | Rendered pixels measured from a 750 x 1334 simulator screenshot, with and without Increase Contrast; DESIGN.md colour table | 1 finding (suggestion) |
| UI | Animation inventory, press states (`PressableStyle`, 0.7 opacity), selected and changed indicators, icon usage | Clear (motion gating is reported under Accessibility) |

## Findings

| Severity | Domain | Location | Before | After | Why | Status |
| --- | --- | --- | --- | --- | --- | --- |
| HIGH | Accessibility | ContentView.swift: rail `proxy.scrollTo` calls (tool bar, Face, Retouch rails), zoom reset (`zoom = 1; pan = .zero`), pan spring-back, tool panel `.animation(.default, value: model.tool)`; Adjustments.swift tool switches and strip scroll; CameraView.swift record button | `withAnimation { proxy.scrollTo(t, anchor: .center) }`, `.animation(.default, value: model.tool)` | `withMovement { … }` and `.animation(Motion.movement, value: model.tool)`. `Motion` in Theme.swift returns no animation when Reduce Motion is on. Opacity fades are kept | Motion ignored Reduce Motion (an escalation trigger). Rails slid, the photo zoomed and panels moved for people who asked for no motion | Fixed |
| HIGH | Accessibility | ContentView.swift `canvasControls`, Compare | A hold-only `onLongPressGesture` labelled "Hold to compare with the original". It stayed in the VoiceOver order while hidden (opacity 0) in Crop and while busy | Label "Compare with the original", a value ("Showing the original" or "Showing your edits"), and `.accessibilityAction { comparing.toggle() }`. Hidden from VoiceOver whenever it is hidden on screen | A pointer path with no keyboard or VoiceOver path (an escalation trigger): a hold can't be performed with Full Keyboard Access or a switch | Fixed |
| HIGH | Accessibility | ContentView.swift `positionFaceControls` (Face, then Position); the canvas Crop frame (`CropFrameOverlay`) | The oval and the crop frame could only be dragged on the photo | Named actions: "Move oval left/right/up/down" (one undo step each, `EditorModel.nudgePosition`), and "Move crop left/right/up/down" and "Make crop larger/smaller" (`stepCrop`, one undo step each) | WCAG 2.5.7 and a pointer-only path (an escalation trigger). Warp, the Heal brush and the Background brush are freehand painting, which is an essential drag under 2.5.7, so they keep drag only | Fixed |
| HIGH | Writing | ContentView.swift alert; EditorModel.swift load, findPeople, save (permission, encode, Photos write); VideoEditView.swift open and save; CameraController.swift save; ContentView.swift video and photo open, and the face-mapping caption | Title "Something went wrong" with messages such as "Couldn't find the people in this photo.", "Couldn't encode the photo." or a bare system description | The title is what failed and the message is the next step: "Couldn't find the people in this photo" / "Use Brush to paint who to keep.", "Couldn't prepare the photo for saving. Tap Save to try again.", "The video couldn't be saved. Check there's space on your iPhone and record again." | Errors that name no way to recover (an escalation trigger), and a vague title | Fixed |
| HIGH | Layout | Theme.swift `HintText` (every tool's helper line), seen on Enhance at 375 pt | `.lineLimit(2)` cut "…Faces stay as th…" with no way to the rest | `.lineLimit` removed; the text wraps (`fixedSize(horizontal: false, vertical: true)` already lets the panel grow) | Truncated content with no way to the full value (an escalation trigger) | Fixed |
| HIGH | Colors | System `Color.secondary` text (HintText, rail and tool bar labels, endpoint words, captions) and `Color.accentColor` text (selected tool and rail labels, edited value badges), light mode | Rendered #8A8A8E on #FFFFFF = 3.44:1; selected tool label #0088FF on its 12% tint = 3.52:1 or less. Both are small text needing 4.5:1 | Suggestion for Jason: give secondary and accent *text* a dynamic colour that matches the approved mockups in light mode (#696971, about 4.9:1, and #0064CC, about 5.9:1), keeping the system colours in dark mode, where they pass (secondary #8D8D93 on black is about 6.4:1) | Body and control text below its required ratio (an escalation trigger). Applied on branch review-suggestions as `Color.textSecondary` and `Color.accentText` in Theme.swift (DESIGN.md updated): re-measured in light mode at 5.44:1 (helper text) and 5.68:1 (selected label); dark mode is unchanged at 6.36:1 and 6.49:1 | Fixed on review-suggestions, pending Jason's choice |
| MEDIUM | Accessibility | ContentView.swift `.dynamicTypeSize(...DynamicTypeSize.xLarge)` on the editor; CameraView.swift and VideoEditView.swift likewise | Text in the editor, camera and video stops growing at xLarge; the accessibility sizes are ignored there (Home is not capped) | Applied: Large Content Viewer (`accessibilityShowsLargeContentViewer`) on every tool bar item, the top bar's Close, Undo, Redo and Save, and Compare, so a long press shows them large at accessibility sizes. Suggestion: let panel text grow past xLarge, letting the panel grow or scroll instead | Applied: Large Content Viewer on the bars, and then the cap removed (Jason's option B). The bars stay one size like system bars; panel text grows through AX5, the panel scrolls past 45% of the height, and rows, footers, the Adjust header and Rotate stack at accessibility sizes. Rendered at AX1, AX3 and AX5 on iPhone SE and AX5 on a Pro Max, light and dark | Fixed (Jason approved removing the cap, 2026-11-13) |
| MEDIUM | Writing | ContentView.swift `warpPanel` ("No face detected.", "Brush Size", "Reset Face") versus the other panels ("No face found in this photo", Spot's "Brush size", "Reset all") | The same state named two ways, and title case beside sentence case for the same element types | Suggestion: "No face found in this photo", "Brush size" and "Reset face" | One vocabulary and one capitalisation policy. Applied on branch review-suggestions (DESIGN.md updated) | Fixed on review-suggestions, pending Jason's choice |

## Verification

Passed:
- **Rendering:** a temporary launch hook opened a sample photo straight into each tool. It was removed before the commit (`grep -c ReviewPhoto PhotoStudio/ContentView.swift` returns 0). Screens were captured on an iPhone SE (3rd generation) simulator, iOS 27.0, 375 pt wide:
  - every tool in light at the default size;
  - Adjust, Retouch, Heal, Background and Home in dark;
  - Home, Retouch and Adjust at accessibility-extra-extra-extra-large;
  - Welcome.
- **Rendered checks:**
  - Home reflows to one column at the largest size with nothing clipped.
  - Editor panels fit at 375 pt.
  - Rails show edge fades where they continue.
  - Disabled and unavailable states keep their values in tertiary colour.
- **After the fixes:** re-rendered Enhance (the helper now wraps in full), Background (the alert now reads "Couldn't find the people in this photo" / "Use Brush to paint who to keep.") and Warp.
- **Contrast:** measured from rendered pixels (`xcrun simctl io screenshot`, darkest glyph pixel against the background) with Increase Contrast off and on (`xcrun simctl ui increase_contrast enabled`). Results: 3.44:1, 3.52:1 and 5.97:1.
- **Tests:** `xcodebuild … test` on the same simulator: 15 of 15 passed. The Release device build succeeded.
- **Source checks:**
  - every icon-only button has an `accessibilityLabel`;
  - every `withAnimation` and `.animation` call was inventoried;
  - hit areas are at least 24 x 24 pt everywhere (tool bar items 66 x 66, top bar and resets 44 x 44, the smallest reset 36 x 32).

Not verified:
- A live VoiceOver walk and Full Keyboard Access navigation on a device. The new actions and labels are checked in source only.
- Face- and person-dependent panel states with real detections. The simulator's Vision finds no faces or people, so only the "No face" and "No person" states were rendered; the filled states were checked on the Mac harness and earlier on the phone.
- Camera and Video, which the simulator can't render.
- Reduce Motion at runtime (the gating is in source).
- RTL.

## Verdict

`Approve`. All six HIGH findings are fixed: five in cc88604, and the light-mode contrast in 9d6554c with Jason's choice of option B. The two MEDIUM findings are fixed too: Warp's wording in 9d6554c, and the Dynamic Type cap removed in the commit after it. Coverage includes every domain; Camera and Video were reviewed in source, and their controls were checked at large sizes in code only, since the simulator can't render them.
