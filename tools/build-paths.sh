# Shared app metadata and output locations for building and installing the release.
workspace=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build_dir="$workspace/local/build"
distribution_dir="$build_dir/distribution"
app_metadata="$workspace/Resources/ProbeInfo.plist"
app_name=$(/usr/bin/plutil -extract CFBundleName raw -o - "$app_metadata")
app_executable=$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$app_metadata")
previous_name='simple-dock'
