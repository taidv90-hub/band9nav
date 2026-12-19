import assert from "node:assert/strict"
import test from "node:test"
import { LIMITS, validateAssetBegin, validatePrepare } from "../src/common/render-protocol.js"

function prepare(overrides = {}) {
  return {
    runId: "nav-run-0123456789",
    sceneId: "scene-0123456789",
    renderer: "raster",
    format: "image/png",
    formatVersion: 1,
    width: 192,
    height: 490,
    bytes: 128,
    sha256: "a".repeat(64),
    primitives: 0,
    ...overrides
  }
}

test("prepare validator exposes every stable bounded rejection", () => {
  assert.equal(LIMITS.width, 192)
  assert.equal(LIMITS.height, 490)
  assert.equal(LIMITS.payloadBytes, 8192)
  const cases = [
    [{ renderer: "canvas" }, "unsupportedRenderer"],
    [{ formatVersion: 2 }, "unsupportedFormatVersion"],
    [{}, "busy"],
    [{ bytes: LIMITS.payloadBytes + 1 }, "payloadTooLarge"],
    [{ primitives: LIMITS.maximumPrimitives + 1 }, "tooManyPrimitives"],
    [{ width: 212 }, "invalidDimensions"],
    [{}, "insufficientStorage"]
  ]
  for (const [overrides, expected] of cases) {
    const options = expected === "busy" ? { prepared: {} } :
      expected === "insufficientStorage" ? { availableStorageBytes: 64 } : {}
    const result = validatePrepare(prepare(overrides), options)
    assert.deepEqual(result, { ok: false, code: expected })
  }
})

test("matching prepare admits begin and stale or missing preparation is rejected", () => {
  const body = prepare()
  const result = validatePrepare(body)
  assert.equal(result.ok, true)
  assert.deepEqual(validateAssetBegin({ ...body, run: body.runId, scene: body.sceneId }, result.prepared), { ok: true })
  assert.equal(validateAssetBegin({ ...body, run: body.runId, scene: body.sceneId }, null).code, "notPrepared")
  assert.equal(validateAssetBegin({ ...body, run: "nav-run-stale", scene: body.sceneId }, result.prepared).code, "notPrepared")
})

test("prepare accepts PNG and JPEG raster bytes but rejects unknown image formats", () => {
  assert.equal(validatePrepare(prepare({ format: "image/png" })).ok, true)
  assert.equal(validatePrepare(prepare({ format: "image/jpeg" })).ok, true)
  assert.equal(validatePrepare(prepare({ format: "image/webp" })).ok, false)
})

test("prepare admits a bounded navigation preview", () => {
  const preview = {
    maneuver: "right", distanceM: 88, street: "Chu Huy Man",
    x: 96, y: 353, heading: 3,
    destinationMode: "edge", destinationX: 180, destinationY: 245
  }
  const result = validatePrepare(prepare({ preview }))
  assert.equal(result.ok, true)
  assert.deepEqual(result.prepared.preview, preview)
  assert.equal(validatePrepare(prepare({ preview: {
    ...preview, destinationX: 180, destinationY: 245
  } })).ok, true)
  assert.equal(validatePrepare(prepare({ preview: {
    ...preview, destinationMode: "visible", destinationX: 180, destinationY: 245
  } })).ok, false)

  for (const invalid of [
    null,
    { maneuver: "fork", distanceM: 88, street: "Chu Huy Man" },
    { maneuver: "right", distanceM: -1, street: "Chu Huy Man" },
    { ...preview, street: "x".repeat(49) },
    { ...preview, x: -1 },
    { ...preview, x: 20, y: 20 },
    { ...preview, heading: 8 },
    { ...preview, destinationY: undefined },
    { ...preview, destinationMode: "hidden", destinationX: 1 }
  ]) assert.equal(validatePrepare(prepare({ preview: invalid })).ok, false)
  for (const direction of ["straight", "left", "right", "uTurn"]) {
    assert.equal(validatePrepare(prepare({ preview: { ...preview, maneuver: "roundabout", roundaboutDirection: direction } })).ok, true)
  }
  for (const direction of ["arrive", "../wrong", null, 2]) {
    assert.equal(validatePrepare(prepare({ preview: { ...preview, maneuver: "roundabout", roundaboutDirection: direction } })).ok, false)
  }
  assert.equal(validatePrepare(prepare({ preview: { ...preview, roundaboutDirection: "straight" } })).ok, false)
})
