# Task 10 report
- `dotnet test RestaurantPos.slnx`: 1287 pass (Domain 109, Infrastructure 583, Api 595), 0 fail.
- `ios/scripts/test.sh unit`: PosKit 923 tests, 1 failure: LANPrinterTransport "connectTimeout rapide" (36 s > 30 s under load; known flake). Re-run alone: 4/4 pass (0.3 s). PosPrinters 41 pass; test_install_epson_sdk.sh OK (run manually since script stops after PosKit failure).
- Playwright (API on :5096, fresh DB, stopped afterwards): 172 passed.
- `ios/scripts/test.sh ui`: 95 passed, 0 failed (xcresult Passed).
- Docs: docs/fiscal.md l.21 (v4), CLAUDE.md (V20 / reçus v4, ReceiptLineSelection note), docs/parite-dotnet-swift.md (new V20 paragraph), progress file.
