GODOT ?= /Applications/Godot.app/Contents/MacOS/Godot
GUT  := addons/gut/gut_cmdln.gd
DOCS_PORT ?= 8060
DOC_XML_DIR ?= docs/generated/xml
DOC_HTML_DIR ?= docs/generated/html
DOC_XML_LOG ?= /tmp/mkit_docs_xml.log
KERNEL_LOG ?= /tmp/mkit_godot_kernel.log
MODULE_LOG ?= /tmp/mkit_godot_modules.log
INT_LOG ?= /tmp/mkit_godot_int.log
DEMO_LOG ?= /tmp/mkit_demo_auto.log
# Automated test targets run Godot through the sandbox wrapper so user:// never
# resolves to the real user directory. Manual targets (run, editor, forest-sample)
# use $(GODOT) directly.
SANDBOX_GODOT := GODOT_BIN="$(GODOT)" $(CURDIR)/tools/godot_sandbox.sh

# Full local gate: dependency layering, module dependency declarations, runtime contract validation, tracked .uid files, docs validation, and every test gate.
check: layering modules-check contract-check uid-check docs-check test

# Run all test gates: unit tests, integration tests, and demo auto-run smoke.
test: ut int demo-test

# Start the current sample game from res://game/bootstrap.tscn.
run:
	$(GODOT) --path . res://game/bootstrap.tscn

# Open this project in the Godot editor.
editor:
	$(GODOT) --path . -e

# Remove generated API docs, temporary integration scenes, and test logs.
clean:
	rm -rf $(DOC_XML_DIR) $(DOC_HTML_DIR)
	rm -f test/integration/tmp_mkit_int_*.tscn
	rm -f $(DOC_XML_LOG) $(KERNEL_LOG) $(MODULE_LOG) $(INT_LOG) $(DEMO_LOG)

# Delete the .godot import cache, then rebuild imports headlessly.
clean-cache:
	rm -rf .godot
	$(GODOT) --headless --import

# Remove temporary integration scenes, then refresh Godot imports.
reimport:
	@rm -f test/integration/tmp_mkit_int_*.tscn
	$(GODOT) --headless --import

# Run addon unit tests after the layering check: sandbox guard reverse checks, kernel, then modules.
ut: layering sandbox-guard-check ut-kernel ut-modules

# Prove the GUT sandbox guard refuses to run outside a marked sandbox (throwaway HOMEs only).
sandbox-guard-check: reimport
	python3 tools/test_check_gut_log.py
	GODOT_BIN="$(GODOT)" sh tools/check_sandbox_guard.sh res://test/unit/kernel

# Run GUT unit tests under test/unit/kernel.
ut-kernel: reimport
	@rm -f "$(KERNEL_LOG)"
	$(SANDBOX_GODOT) --headless --log-file $(KERNEL_LOG) -s $(GUT) -gdir=res://test/unit/kernel -gexit
	python3 tools/check_gut_log.py "$(KERNEL_LOG)"

# Run GUT unit tests under test/unit/modules.
ut-modules: reimport
	@rm -f "$(MODULE_LOG)"
	$(SANDBOX_GODOT) --headless --log-file $(MODULE_LOG) -s $(GUT) -gdir=res://test/unit/modules -gexit
	python3 tools/check_gut_log.py "$(MODULE_LOG)"

# Run integration tests under test/integration after layering and reimport.
int: layering reimport
	@rm -f "$(INT_LOG)"
	$(SANDBOX_GODOT) --headless --log-file $(INT_LOG) -s $(GUT) -gdir=res://test/integration -gexit
	python3 tools/check_gut_log.py "$(INT_LOG)"

# Run the playable demo headlessly with --demo-auto-run through the sandbox entry; fails on any error output.
demo-test:
	GODOT_BIN="$(GODOT)" python3 tools/run_demo_test.py --log-file $(DEMO_LOG)

# Serve docs/ locally on DOCS_PORT, default 8060.
docs-server:
	@lsof -ti tcp:$(DOCS_PORT) | xargs kill -9 2>/dev/null || true
	python3 -m http.server $(DOCS_PORT) --directory docs

# Regenerate Godot doctool XML for res://addons/mkit.
docs-xml: reimport
	@rm -rf $(DOC_XML_DIR)
	@mkdir -p $(DOC_XML_DIR)
	$(GODOT) --headless --log-file $(DOC_XML_LOG) --path . --doctool $(DOC_XML_DIR) --gdscript-docs res://addons/mkit

# Rebuild static API HTML from generated doctool XML.
docs-html:
	python3 tools/generate_api_html.py --xml-dir $(DOC_XML_DIR) --out-dir $(DOC_HTML_DIR)

# Regenerate both doctool XML and static API HTML.
docs-api: docs-xml docs-html

# Check doc comments, generated API freshness, links, nav, cookbook sections, and stale demo paths.
docs-check:
	python3 tools/check_gd_doc_comments.py
	$(MAKE) docs-api
	python3 tools/check_generated_docs_fresh.py --xml-dir $(DOC_XML_DIR) --html-dir $(DOC_HTML_DIR)
	python3 tools/check_docs_sync.py

# Enforce kernel/modules/game dependency boundaries.
layering:
	python3 tools/check_layering.py

# Check that service accesses in addons/mkit match the module requires/optional declarations.
modules-check:
	python3 tools/test_check_module_requires.py
	python3 tools/check_module_requires.py

# Check stable runtime ids and entity scene contracts.
contract-check:
	python3 tools/test_check_runtime_contracts.py
	python3 tools/check_runtime_contracts.py

# Check that every tracked script and shader has a tracked .uid file, and that no .uid is orphaned.
uid-check:
	python3 tools/test_check_script_uids.py
	python3 tools/check_script_uids.py

# Audit cookbook field-documentation coverage.
cookbook-fields:
	sh tools/audit_cookbook_fields.sh

.NOTPARALLEL:
.PHONY: check test run editor clean clean-cache reimport ut sandbox-guard-check ut-kernel ut-modules int demo-test docs-server docs-xml docs-html docs-api docs-check layering modules-check contract-check uid-check cookbook-fields
.PHONY: forest-sample forest-test
forest-sample:
	$(GODOT) --path . --rendering-method gl_compatibility --resolution 1280x720 --scene res://game/whispering_forest/bootstrap.tscn

forest-test: reimport
	GODOT_BIN="$(GODOT)" GODOT="$(CURDIR)/tools/godot_sandbox.sh" python3 game/whispering_forest/tools/verify.py
