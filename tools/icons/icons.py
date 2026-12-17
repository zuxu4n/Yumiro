"""The icons Apple has no symbol for, drawn here and written into the asset catalog.

    python3 tools/icons/icons.py            writes PhotoStudio/Assets.xcassets/Icons
    python3 tools/icons/icons.py <folder>   writes each icon there as one plain SVG instead, to look at

Most icons in the app are Apple's SF Symbols: `StudioIcon.apple` in Theme.swift names them. Look there first, and draw one
here only when no symbol says it. Drawn ones have to pass for Apple's in the same row: the real thing rather than a sign for
it, closed outlines, solid parts beside the lines, no sparkles, no smileys. A 24 x 24 grid with about 2 units left clear
around the edge, lines 1.6 units thick with round ends and corners.

Face, Makeup, Nose, Skin and Hair are the exception (the user, 2026-12-16): a lighter, friendlier look on the same grid and
lines. Thin outlines left open where a small mark sits, one thing tucked behind another, Face as ^ω^ with no outline, and a
sparkle on Skin only.
"""
import json, os, shutil, sys


def star(x, y, r, pinch=0.16):
    """A four-pointed sparkle with curved sides."""
    k = r * pinch
    return (f'M{x} {y - r:g}C{x + k * .6:g} {y - r * .42:g} {x + r * .42:g} {y - k * .6:g} {x + r:g} {y}'
            f'C{x + r * .42:g} {y + k * .6:g} {x + k * .6:g} {y + r * .42:g} {x} {y + r:g}'
            f'C{x - k * .6:g} {y + r * .42:g} {x - r * .42:g} {y + k * .6:g} {x - r:g} {y}'
            f'C{x - r * .42:g} {y - k * .6:g} {x - k * .6:g} {y - r * .42:g} {x} {y - r:g}Z')


def circle(x, y, r):
    return f'M{x - r:g} {y}a{r} {r} 0 1 0 {2 * r:g} 0a{r} {r} 0 1 0 {-2 * r:g} 0Z'


def turned(d, degrees=45):
    """A path turned about the middle of the grid."""
    return (d, degrees)


def heavy(d, width):
    """A line drawn at another thickness than its icon's 1.6."""
    return (d, 0, width)


def rect(x, y, w, h, r):
    return f'M{x + r:g} {y}h{w - 2 * r:g}a{r} {r} 0 0 1 {r} {r}v{h - 2 * r:g}a{r} {r} 0 0 1 {-r} {r}h{-(w - 2 * r):g}a{r} {r} 0 0 1 {-r} {-r}v{-(h - 2 * r):g}a{r} {r} 0 0 1 {r} {-r}Z'


# Face: ^^ eyes over a cat's :3 mouth, no outline.
FACE = (['M5.75 13.9C5.75 17.28 8.13 18.78 10 17.53C11.25 16.78 12 15.53 12 14.15C12 15.53 12.75 16.78 14 17.53C15.88 18.78 18.25 17.28 18.25 13.9',
         'M6 9.1L8.2 6.3L10.4 9.1', 'M13.6 9.1L15.8 6.3L18 9.1'], [])
# An oval face a little wider above than below, open at the top right; drawn by a smooth curve through every 15 degrees.
FACE_OPEN = ('M18.65 7.62C18.73 7.97 19.05 9.01 19.12 9.74C19.19 10.47 19.16 11.25 19.06 12C18.97 12.75 18.77 13.53 18.53 14.24'
             'C18.29 14.96 17.96 15.67 17.61 16.31C17.25 16.95 16.82 17.55 16.38 18.06C15.94 18.57 15.45 19.03 14.95 19.38'
             'C14.45 19.73 13.92 20.01 13.39 20.18C12.87 20.35 12.32 20.42 11.78 20.39C11.25 20.37 10.7 20.24 10.18 20.02'
             'C9.66 19.8 9.14 19.48 8.65 19.08C8.17 18.68 7.69 18.18 7.27 17.63C6.84 17.08 6.44 16.45 6.11 15.78'
             'C5.78 15.12 5.49 14.39 5.28 13.66C5.08 12.93 4.93 12.15 4.87 11.4C4.82 10.65 4.84 9.87 4.95 9.16'
             'C5.07 8.44 5.27 7.73 5.56 7.09C5.85 6.45 6.24 5.85 6.7 5.34C7.15 4.83 7.7 4.37 8.28 4.02'
             'C8.87 3.67 9.53 3.39 10.2 3.22C10.87 3.05 11.93 3.04 12.28 3.01')
# The rest of the head around the jaw, as dots.
CROWN = [circle(x, y, .9) for x, y in [(5.66, 7.04), (7.59, 4.56), (10.43, 3.18), (13.57, 3.18), (16.41, 4.56), (18.34, 7.04)]]

# name: (lines, solid shapes)   each a list of paths; a shape inside another is a hole
ICONS = {
    'face': FACE,
    # A lipstick in front of a pointed brush, whose handle stops short of it as if behind.
    'makeup': (['M15.97 8.41C15.97 8.02 15.71 6.79 15.93 6.07C16.16 5.36 16.76 4.58 17.31 4.1C17.86 3.61 18.68 3.35 19.25 3.14'
                'C19.81 2.92 20.38 2.64 20.7 2.82C21.02 3 21.05 3.64 21.15 4.24C21.25 4.83 21.44 5.67 21.29 6.4C21.14 7.12 20.78 8.02 20.27 8.57'
                'C19.75 9.13 18.57 9.52 18.23 9.71',
                'M15.97 8.41L14.83 10.98L16.57 11.98L18.23 9.71', 'M15.7 11.48L12.58 16.89',
                'M6.4 11.2V7.4L9.8 5.4V11.2', 'M5.8 11.2H10.4V14H5.8Z', 'M4.8 14H11.4V20A1 1 0 0 1 10.4 21H5.8A1 1 0 0 1 4.8 20Z'], []),

    # Parts of the face
    'part.face': FACE,
    'part.nose': (['M10.6 3.4C10.6 7.4 10.1 10.4 8.6 12.9',
                   'M7.9 13.6C6.9 14.2 6.3 15 6.3 15.9C6.3 17.6 8.1 18.7 9.7 17.9C10.6 19.2 13.4 19.2 14.3 17.9C15.9 18.7 17.7 17.6 17.7 15.9C17.7 15 17.1 14.2 16.1 13.6',
                   'M13.4 3.4C13.4 5.6 13.6 7.6 14 9.2'], []),
    'part.jaw': ([heavy('M5 11.4C5.2 13.6 5.8 15.2 7 16.6L9.4 19.4C10.9 21.1 13.1 21.1 14.6 19.4L17 16.6C18.2 15.2 18.8 13.6 19 11.4', 2.3)], CROWN),

    # Retouch and Makeup
    'part.skin': ([FACE_OPEN, 'M7.4 12.4C7.3 10.2 8.3 8.2 10.1 7'], [star(18.4, 4.3, 2.5)]),   # a shine on the cheek
    'part.hair': (['M5.4 19.2C3.8 16.4 3.7 12 4.4 9.4C5.4 5.4 8.4 3.2 12 3.2C15.6 3.2 18.6 5.4 19.6 9.4C20.3 12 20.2 16.4 18.6 19.2',
                   'M7.3 11.4C7.5 16.4 9.5 20 12 20C14.5 20 16.5 16.4 16.7 11.4',
                   'M14.2 5.4C12.6 9 10.2 10.8 7.3 11.4M14.2 5.4C15.2 7.8 16 9.8 16.7 11.4'], []),   # a bob with a side fringe
    'part.teeth': (['M14.6 6.5C13.6 6.3 12.8 5.9 12 5.3C10.7 4.5 9.4 3.4 7.6 3.4C5.2 3.4 3.7 5.3 3.7 7.9C3.7 10.4 5 12 5.5 14.6C5.9 17 6.1 20.7 7.8 20.7C10 20.7 9.1 14.7 12 14.7C14.9 14.7 14 20.7 16.2 20.7C17.9 20.7 18.1 17 18.5 14.6C19 12 20.3 10.4 20.3 7.9C20.3 5.3 18.8 3.4 16.4 3.4C14.6 3.4 13.3 4.5 12 5.3'], []),
    'part.lipstick': (['M8.6 13.2V9.6H15.4V13.2', rect(7.2, 13.2, 9.6, 8, 1.2)], ['M9.2 9.6V6.3C9.2 4.3 11.6 2.5 14.8 2V9.6Z']),
    'part.blush': ([circle(12, 8.9, 6.3), heavy('M9 9.3L12.4 5.9M11.8 11.1L14.8 8.1', 1.3)], [rect(3.6, 16.9, 16.8, 4.5, 2.25)]),
    'part.eyeliner': ([heavy('M5.2 14.8C7 17 9.3 18 12 18C14.8 18 17 16.8 18.6 14.4', 1.5)],
                      ['M2 13.6C4.8 8.6 8.6 6.4 12.2 6.4C15.4 6.4 17.4 7.8 19 8.4C20.4 8.8 21.6 8 22.6 6.4C22.9 9.8 21 12 18.6 11.8C17 10.2 14.8 9 12.2 9C8.8 9 5.6 10.6 2 13.6Z',
                       circle(12, 13.4, 3.1) + circle(13.1, 12.3, .8)]),

    # Body
    'body.waist': (['M7.6 2.8C7.4 7 9.4 8.6 9.4 11.4C9.4 14.8 6 16 6 21.2M16.4 2.8C16.6 7 14.6 8.6 14.6 11.4C14.6 14.8 18 16 18 21.2',
                    heavy('M1.8 11.4H5.8M4.2 9.7L5.9 11.4L4.2 13.1M22.2 11.4H18.2M19.8 9.7L18.1 11.4L19.8 13.1', 1.5)], []),
    'body.legs': ([], ['M6.2 2.6H11.5C11.9 7 11.5 10.4 11 13.2C10.8 15.4 10.8 17.4 10.8 19.2C10.8 20.8 10.6 21.4 9.6 21.4H6.6C5.6 21.4 5.5 20.4 6.5 20C7.6 19.6 8 19.2 7.9 18C7.8 16 7.1 15 7.2 12.8C6.4 9.4 5.9 6 6.2 2.6Z',
                       'M17.8 2.6H12.5C12.1 7 12.5 10.4 13 13.2C13.2 15.4 13.2 17.4 13.2 19.2C13.2 20.8 13.4 21.4 14.4 21.4H17.4C18.4 21.4 18.5 20.4 17.5 20C16.4 19.6 16 19.2 16.1 18C16.2 16 16.9 15 16.8 12.8C17.6 9.4 18.1 6 17.8 2.6Z']),
    'body.taller': (['M17.6 21V3.2M14.4 6.4L17.6 3.2L20.8 6.4'],
                    [circle(8, 4.2, 2), 'M6 7.2H10A2 2 0 0 1 12 9.2V13.6A.9 .9 0 0 1 10.2 13.6V10.4H10V20.6A1 1 0 0 1 8.2 20.6V14.6H7.8V20.6A1 1 0 0 1 6 20.6V10.4H5.8V13.6A.9 .9 0 0 1 4 13.6V9.2A2 2 0 0 1 6 7.2Z']),
}

# What the Adjust tool shows keeps its first drawings, most with a soft tint (the user, 2026-12-16); lines 1.5 units.
# name: (lines, tints, solid dots)
ADJUST = {
    'crop': (['M7 2.75V15A2 2 0 0 0 9 17H21.25', 'M2.75 7H15A2 2 0 0 1 17 9V21.25'], [rect(7, 7, 10, 10, 2)], []),
    'rotate': (['M20.25 4.25V8.75H15.75', 'M19.9 8.75C18.5 5.4 15.5 3.25 12 3.25C7.2 3.25 3.25 7.2 3.25 12C3.25 16.8 7.2 20.75 12 20.75C16.1 20.75 19.5 18 20.5 14.2', turned(rect(8.75, 8.75, 6.5, 6.5, 1.5), 15)], [turned(rect(8.75, 8.75, 6.5, 6.5, 1.5), 15)], []),
    'auto': ([circle(12, 12, 9.25), star(12, 12, 5.25)], [star(12, 12, 5.25)], []),
    'filters': ([circle(12, 8.5, 5.5), circle(8, 15.25, 5.5), circle(16, 15.25, 5.5)], [circle(12, 8.5, 5.5), circle(8, 15.25, 5.5), circle(16, 15.25, 5.5)], []),
    'brightness': ([circle(12, 12, 4), 'M12 2.75V4.75M12 19.25V21.25M2.75 12H4.75M19.25 12H21.25M5.46 5.46L6.87 6.87M17.13 17.13L18.54 18.54M5.46 18.54L6.87 17.13M17.13 6.87L18.54 5.46'], [circle(12, 12, 4)], []),
    'contrast': ([circle(12, 12, 9.25), 'M12 2.75V21.25'], ['M12 2.75A9.25 9.25 0 0 1 12 21.25Z'], []),
    'saturation': (['M12 2.75C6.9 2.75 2.75 6.9 2.75 12C2.75 17.1 6.9 21.25 12 21.25C13.6 21.25 14.5 20.1 14.5 18.9C14.5 17.4 13.6 17 13.6 15.7C13.6 14.6 14.5 13.75 15.7 13.75H18C20 13.75 21.25 12.6 21.25 10.8C21.25 6.2 17.1 2.75 12 2.75Z'],
                   ['M12 2.75C6.9 2.75 2.75 6.9 2.75 12C2.75 17.1 6.9 21.25 12 21.25C13.6 21.25 14.5 20.1 14.5 18.9C14.5 17.4 13.6 17 13.6 15.7C13.6 14.6 14.5 13.75 15.7 13.75H18C20 13.75 21.25 12.6 21.25 10.8C21.25 6.2 17.1 2.75 12 2.75Z'],
                   [circle(7.2, 13, 1.25), circle(8.6, 8.4, 1.25), circle(13, 6.8, 1.25), circle(17, 9.2, 1.25)]),
    'warmth': (['M8.25 5.5A2.75 2.75 0 0 1 13.75 5.5V13.2A4.5 4.5 0 1 1 8.25 13.2Z', 'M11 9V16.75', 'M17 4.5H20M17 8H19M17 11.5H20'], ['M8.25 10H13.75V13.2A4.5 4.5 0 1 1 8.25 13.2Z'], [circle(11, 16.75, 1.6)]),
    'turn.left': ([rect(9.75, 10, 11, 11, 2.5), 'M13 3.75H10.25A5.5 5.5 0 0 0 4.75 9.25V12.25M2.25 9.75L4.75 12.25L7.25 9.75'], [rect(9.75, 10, 11, 11, 2.5)], []),
    'turn.right': ([rect(3.25, 10, 11, 11, 2.5), 'M11 3.75H13.75A5.5 5.5 0 0 1 19.25 9.25V12.25M16.75 9.75L19.25 12.25L21.75 9.75'], [rect(3.25, 10, 11, 11, 2.5)], []),
    'flip.across': (['M9 6V18.5H3.25Z', 'M15 6V18.5H20.75Z', 'M12 3V4.5M12 8.25V10.25M12 13.75V15.75M12 19.5V21'], ['M15 6V18.5H20.75Z'], []),
    'flip.updown': (['M6 9H18.5V3.25Z', 'M6 15H18.5V20.75Z', 'M3 12H4.5M8.25 12H10.25M13.75 12H15.75M19.5 12H21'], ['M6 15H18.5V20.75Z'], []),
    'reset': (['M3.75 4.25V8.75H8.25', 'M4.1 8.75C5.5 5.4 8.5 3.25 12 3.25C16.8 3.25 20.75 7.2 20.75 12C20.75 16.8 16.8 20.75 12 20.75C7.9 20.75 4.5 18 3.5 14.2'], [], []),
    'crop.free': (['M3.25 8V6A2.75 2.75 0 0 1 6 3.25H8M16 3.25H18A2.75 2.75 0 0 1 20.75 6V8M20.75 16V18A2.75 2.75 0 0 1 18 20.75H16M8 20.75H6A2.75 2.75 0 0 1 3.25 18V16'], [rect(6.5, 6.5, 11, 11, 1.5)], []),
}


def svg(body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none">{body}</svg>\n'


def shape(d):
    return f'd="{d}"' if isinstance(d, str) else f'd="{d[0]}" transform="rotate({d[1]} 12 12)"'


def picture(lines, dots, width):
    body = ''.join(f'<path {shape(d)} stroke="#000" stroke-width="{d[2] if len(d) == 3 else width}" stroke-linecap="round" stroke-linejoin="round"/>' for d in lines)
    return svg(body + ''.join(f'<path {shape(d)} fill="#000"{' fill-rule="evenodd"' if width != 1.5 else ''}/>' for d in dots))


def tint(tints):
    return svg(''.join(f'<path {shape(d)} fill="#000" fill-rule="evenodd"/>' for d in tints))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, '..', '..', 'PhotoStudio', 'Assets.xcassets', 'Icons')
    pictures = {f'{name}.line': picture(lines, dots, 1.6) for name, (lines, dots) in ICONS.items()}
    for name, (lines, tints, dots) in ADJUST.items():
        pictures[f'{name}.line'] = picture(lines, dots, 1.5)
        if tints: pictures[f'{name}.tint'] = tint(tints)
    if len(sys.argv) > 1:
        os.makedirs(sys.argv[1], exist_ok=True)
        for f in os.listdir(sys.argv[1]):
            if f.endswith('.svg'): os.remove(os.path.join(sys.argv[1], f))
        for name, text in pictures.items():
            open(os.path.join(sys.argv[1], name + '.svg'), 'w').write(text)
        return
    shutil.rmtree(out, ignore_errors=True)   # only ever holds what this script writes
    os.makedirs(out)
    info = {'author': 'xcode', 'version': 1}
    json.dump({'info': info, 'properties': {'provides-namespace': False}}, open(os.path.join(out, 'Contents.json'), 'w'), indent=2)
    for name, text in pictures.items():
        d = os.path.join(out, f'icon.{name}.imageset')
        os.makedirs(d)
        open(os.path.join(d, f'{name}.svg'), 'w').write(text)
        json.dump({'images': [{'filename': f'{name}.svg', 'idiom': 'universal'}], 'info': info,
                   'properties': {'preserves-vector-representation': True, 'template-rendering-intent': 'template'}},
                  open(os.path.join(d, 'Contents.json'), 'w'), indent=2)


if __name__ == '__main__':
    main()
