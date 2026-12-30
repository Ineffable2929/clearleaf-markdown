# The leaf icon

`ClearleafLeaf.svg` is the original. The dark and tinted versions use the same leaf with other colors.

- `ClearleafLeaf.svg`: evergreen background, warm paper leaf.
- `ClearleafLeaf-dark.svg`: dark background, pale sage leaf.
- `ClearleafLeaf-tinted.svg`: black and white, for tinted Home Screens.

To change the icon, edit `ClearleafLeaf.svg`, then run this from the top of the repository:

```sh
xcrun swiftc SharedAssets/render-icons.swift -o /tmp/clearleaf-render-icons
/tmp/clearleaf-render-icons "$PWD"
python3 SharedAssets/sync-icon-assets.py
```

The first two commands draw the PNG files. The last one copies them into the iPad and iPhone apps. The small renderer only understands plain rectangles and `M`, `C` and `Z` path commands.
