# Logo

`campvan-logo.svg` is the source of the app icon: a van over a charge bar,
on deep teal (#0F3B3A), with the bar in green (#4ADE80).

To regenerate `CampvanDash/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png`
(1024 × 1024, no transparency: App Store icons must be opaque):

    qlmanage -t -s 1024 -o /tmp campvan-logo.svg
    sips -s format jpeg -s formatOptions 100 /tmp/campvan-logo.svg.png --out /tmp/flat.jpg
    sips -s format png /tmp/flat.jpg --out ../CampvanDash/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png

iOS rounds the corners itself, so the source is a plain square.
