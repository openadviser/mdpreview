//
//  SettleEditsOutcomeTests.swift
//  mdpreview — Tests
//
//  Locks the P0.8 structured settleEdits decode: `{status, editId?, phase?}` from
//  callAsyncJavaScript → `SettleEditsOutcome`. Everything malformed collapses to
//  `.unavailable` (bundle drift — callers proceed permissively: an old bundle has
//  no ghost/commit machinery, so detach detaches and save saves) — EXCEPT the
//  `pending` phase, which defaults to `.committing`. Both phases require the
//  edit’s own native verdict. A failed settle call is kept distinct for Save
//  and Duplicate (`SettleEditsCallResult.callFailed`), except when the web content
//  process is gone (no live editor → `.unavailable`).
//

import XCTest
import WebKit

final class SettleEditsOutcomeTests: XCTestCase {

    private let editId = "edit-0123456789abcdef0123456789abcdef"

    func testIdleDecodes() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "idle"]),
            .idle)
    }

    func testCancelledDecodes() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "cancelled"]),
            .cancelled)
    }

    func testPostedDecodesWithEditId() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "posted", "editId": editId]),
            .posted(editId: editId))
    }

    func testPendingDecodesBothContractPhases() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "pending", "editId": editId, "phase": "committing"]),
            .pending(editId: editId, phase: .committing))
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "pending", "editId": editId, "phase": "applying"]),
            .pending(editId: editId, phase: .applying))
    }

    func testUnknownOrMissingPendingPhaseDegradesToCommitting() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "pending", "editId": editId]),
            .pending(editId: editId, phase: .committing))
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "pending", "editId": editId, "phase": "settling"]),
            .pending(editId: editId, phase: .committing))
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(
                fromJSValue: ["status": "pending", "editId": editId, "phase": 7]),
            .pending(editId: editId, phase: .committing))
    }

    // MARK: Bundle drift / malformed shapes → .unavailable

    func testNilAndNullAreUnavailable() {
        // The typeof guard in the JS body returns null when window.mdpreview has no
        // settleEdits (old bundle); WebKit surfaces that as NSNull or nil.
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: nil), .unavailable)
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: NSNull()), .unavailable)
    }

    func testNonObjectValuesAreUnavailable() {
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: "idle"), .unavailable)
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: 42), .unavailable)
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: [1, 2, 3]), .unavailable)
        XCTAssertEqual(WebPreviewHost.settleEditsOutcome(fromJSValue: true), .unavailable)
    }

    func testUnknownStatusIsUnavailable() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "settling"]),
            .unavailable)
    }

    func testMissingOrNonStringStatusIsUnavailable() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["editId": editId]),
            .unavailable)
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": 7]),
            .unavailable)
    }

    func testPostedOrPendingWithoutEditIdIsUnavailable() {
        // An editId-carrying status without the editId is undecodable — callers must
        // not fabricate a wait key, so it degrades to permissive .unavailable.
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "posted"]),
            .unavailable)
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "pending"]),
            .unavailable)
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "posted", "editId": ""]),
            .unavailable)
        XCTAssertEqual(
            WebPreviewHost.settleEditsOutcome(fromJSValue: ["status": "posted", "editId": NSNull()]),
            .unavailable)
    }

    // MARK: Call failures (Save / Duplicate keep them distinct)

    func testSuccessfulCallDecodesTheOutcome() {
        XCTAssertEqual(
            WebPreviewHost.settleEditsCallResult(from: .success(["status": "idle"])),
            .settled(.idle))
        // typeof-guard miss (old bundle) is still "no live editor", not a failure.
        XCTAssertEqual(
            WebPreviewHost.settleEditsCallResult(from: .success(NSNull())),
            .settled(.unavailable))
    }

    func testFailedCallToALiveEditorIsCallFailed() {
        let jsException = NSError(
            domain: WKError.errorDomain, code: WKError.Code.javaScriptExceptionOccurred.rawValue)
        XCTAssertEqual(WebPreviewHost.settleEditsCallResult(from: .failure(jsException)), .callFailed)
        let unknown = NSError(domain: WKError.errorDomain, code: WKError.Code.unknown.rawValue)
        XCTAssertEqual(WebPreviewHost.settleEditsCallResult(from: .failure(unknown)), .callFailed)
        let foreign = NSError(domain: NSCocoaErrorDomain, code: 1)
        XCTAssertEqual(WebPreviewHost.settleEditsCallResult(from: .failure(foreign)), .callFailed)
    }

    func testGoneWebContentProcessIsNoLiveEditor() {
        for code in [WKError.Code.webContentProcessTerminated, .webViewInvalidated] {
            let error = NSError(domain: WKError.errorDomain, code: code.rawValue)
            XCTAssertEqual(
                WebPreviewHost.settleEditsCallResult(from: .failure(error)), .settled(.unavailable))
        }
    }
}
