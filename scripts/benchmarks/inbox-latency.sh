#!/bin/bash
# Run on an isolated GitHub macOS runner: UI automation needs a desktop.
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
    echo "Use the Inbox latency workflow to run this benchmark on a remote desktop." >&2
    exit 1
fi
root=$(git rev-parse --show-toplevel)
revision=$(git rev-parse --verify --end-of-options "$1^{commit}")
name=$2
work="$RUNNER_TEMP/mail-benchmark-$name"
block=${3:-first}
if [[ "$block" == first ]]; then
mkdir -p "$work"
git archive "$revision" | tar -x -C "$work"
cd "$work"
# The product name of the measured revision (a baseline from before the
# rename to DreaMail has other folders, scheme and switch names). The
# benchmark files are written for the current name and adapted to it.
product=$(sed -n 's/^name: //p' project.yml)
upper=$(printf '%s' "$product" | tr '[:lower:]' '[:upper:]')
lower=$(printf '%s' "$product" | tr '[:upper:]' '[:lower:]')
for file in InboxLatencyTests.swift:"Tests/${product}UITests" MailLatencyProbe.swift:"Sources/$product/UI"; do
    sed -e "s/DREAMAIL_/${upper}_/g" -e "s/dreamail\./${lower}./g" \
        "$root/scripts/benchmarks/${file%%:*}" > "${file#*:}/${file%%:*}"
done
export BENCHMARK_PRODUCT="$product"
# Extend only the disposable source tree. The shipped app and the recorded
# revisions remain untouched. Keep the original inbox rows above the replicas.
python3 - <<'PY'
import os
from pathlib import Path
product = os.environ["BENCHMARK_PRODUCT"]
source = Path("Sources", product, "Support", "DemoSeed.swift")
text = source.read_text()
anchor = "                for msg in seedMessages {"
assert text.count(anchor) == 1
text = text.replace(anchor, """                for index in seedMessages.indices where seedMessages[index].id.contains("-x") {
                    seedMessages[index].date = seedMessages[index].date.addingTimeInterval(-60 * 86_400)
                }
                let index = seedMessages.firstIndex { $0.threadId == "\\(account):t2" }!
                let original = seedMessages[index]
                seedMessages[index].bodyText = String(repeating: "Scroll benchmark paragraph. Read the project update.\\n\\n", count: 100)
                for n in 1...39 {
                    var reply = original
                    reply.gmailId += "-reply-\\(n)"
                    reply.id += "-reply-\\(n)"
                    reply.date = original.date.addingTimeInterval(-Double(n) * 3600)
                    reply.messageIdHeader = "<bench-\\(n)@example.org>"
                    reply.bodyText = "Earlier benchmark reply."
                    seedMessages.append(reply)
                }
""" + anchor)
source.write_text(text)
def insert_after(filename, anchor, addition):
    path = Path("Sources", product, "UI", filename)
    text = path.read_text()
    assert text.count(anchor) == 1, anchor
    path.write_text(text.replace(anchor, anchor + addition))
insert_after("ThreadListView.swift", ".onAppear { recomputeLayout(scrollProxy: proxy) }",
             '\n            .background { if !grouped.isEmpty { MailLatencyProbe(name: "inbox") } }')
insert_after("ThreadDetailView.swift", "Text(PlainTextLinks.attributed(text))",
             '\n            .background { MailLatencyProbe(name: text.contains("Scroll benchmark paragraph") ? "long" : "short") }')

PY
xcodegen generate
action="test"
else
    cd "$work"
    product=$(sed -n 's/^name: //p' project.yml)
    action=test-without-building
fi
# The UI-test bundle identity (as `make ui-test`) keeps fixtures separate and
# lets the app clear them per launch; a revision from before that setting
# ignores it. Compile app code with release optimization for both revisions.
# The test runner uses the same settings.
xcodebuild "$action" -project "$product.xcodeproj" -scheme "${product}UITests" \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$work/build" \
    -clonedSourcePackagesDirPath "$RUNNER_TEMP/mail-benchmark-packages" \
    -parallel-testing-enabled NO -only-testing:"${product}UITests/InboxLatencyTests" \
    SWIFT_OPTIMIZATION_LEVEL=-O CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    DREAMAIL_DEBUG_BUNDLE_ID=io.github.bateman.DreaMail.uitest \
    > "$RUNNER_TEMP/mail-benchmark-$name-$block.log" 2>&1 || {
        tail -100 "$RUNNER_TEMP/mail-benchmark-$name-$block.log"; exit 1
    }
grep -E '^MAIL_(NATIVE|LATENCY|STAGES) ' "$RUNNER_TEMP/mail-benchmark-$name-$block.log"
