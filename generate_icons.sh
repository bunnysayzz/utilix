#!/bin/bash

# Icon generation script for Utilix
echo "🎨 Generating Utilix app icons..."

# Check if source image exists
if [ ! -f "Sources/Resources/UtilixAppIcon.png" ]; then
    echo "❌ Error: UtilixAppIcon.png not found in Sources/Resources/"
    echo "Please ensure you have the source PNG file before running this script."
    exit 1
fi

# Clean up previous iconset and icns files
echo "🧹 Cleaning up previous icon files..."
rm -rf Utilix.iconset
rm -f Sources/Resources/Utilix.icns

# Create iconset directory
echo "📁 Creating iconset directory..."
mkdir -p Utilix.iconset

# Generate all required icon sizes
echo "🖼️  Generating icon sizes..."
sips -z 16 16 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_16x16.png
sips -z 32 32 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_16x16@2x.png
sips -z 32 32 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_32x32.png
sips -z 64 64 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_32x32@2x.png
sips -z 128 128 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_128x128.png
sips -z 256 256 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_128x128@2x.png
sips -z 256 256 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_256x256.png
sips -z 512 512 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_256x256@2x.png
sips -z 512 512 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_512x512.png
sips -z 1024 1024 Sources/Resources/UtilixAppIcon.png --out Utilix.iconset/icon_512x512@2x.png

# Convert iconset to icns
echo "🔄 Converting to .icns format..."
iconutil -c icns Utilix.iconset

# Move icns file to Resources
echo "📦 Moving .icns file to Resources..."
mv Utilix.icns Sources/Resources/

# Clean up iconset directory
echo "🧹 Cleaning up temporary files..."
rm -rf Utilix.iconset

echo "✅ Icon generation complete!"
echo "📍 App icon: Sources/Resources/Utilix.icns"
echo "📍 Menu bar icon: Sources/Resources/UtilixMenuBar.png"
echo "🚀 Run ./build.sh to build with the new icons" 