--!strict

local Design = require "@self/design"
local DesignAudits = require "@self/design-audits"
local Prejudge = require "@self/prejudge"
local RowPins = require "@self/row-pins"
local Seal = require "@self/seal"
local Validation = require "@self/validation"

export type Subject = Seal.Subject
export type Issue = Validation.Issue
export type ExpectedBuild = Validation.Expected
export type Requirement = Validation.Requirement
export type Cell = Validation.Cell
export type Attestation = Validation.Attestation
export type Terms = Validation.Terms
export type Policy = Validation.Policy
export type Result = Validation.Result
export type SealOptions = Seal.SealOptions
export type SealIssue = Seal.Issue
export type Sealed = Seal.Sealed
export type ReviewBinding = Seal.ReviewBinding
export type AcceptanceRow = RowPins.Row
export type RowFormat = RowPins.Format
export type RowPolicy = RowPins.Policy
export type RowVerdict = RowPins.Verdict
export type PrejudgeCapture = Prejudge.Capture
export type PrejudgeReaders = Prejudge.Readers
export type PrejudgePolicy = Prejudge.Policy
export type PrejudgeResult = Prejudge.Result
export type DesignTargetKind = Design.TargetKind
export type DesignCaptureSpec = Design.DesignCaptureSpec
export type DesignRect = Design.Rect
export type DesignLayoutElement = Design.LayoutElement
export type DesignLayoutConfig = Design.LayoutAuditConfig
export type DesignLayoutFinding = Design.LayoutFinding
export type DesignFinding = DesignAudits.Finding
export type DesignAuditSummary = DesignAudits.Summary
export type DesignVector3 = DesignAudits.Vector3
export type DesignBounds3 = DesignAudits.Bounds3
export type DesignPartSample = DesignAudits.PartSample
export type DesignScene3DSample = DesignAudits.Scene3DSample
export type DesignScene3DConfig = DesignAudits.Scene3DAuditConfig
export type DesignPoseFrame = DesignAudits.PoseFrame
export type DesignMotionConfig = DesignAudits.MotionAuditConfig
export type DesignSoundSample = DesignAudits.SoundSample
export type DesignAudioConfig = DesignAudits.AudioAuditConfig
export type DesignReadabilitySample = DesignAudits.ReadabilitySample
export type DesignReadabilityConfig = DesignAudits.ReadabilityAuditConfig
export type DesignArtifact = Design.CaptureArtifact
export type DesignPacketOptions = Design.PacketOptions
export type DesignEntry = Design.Entry
export type DesignManifest = Design.Manifest
export type DesignPacket = Design.Packet

return {
	seal = Seal.seal,
	bindReview = Seal.bindReview,
	validate = Validation.validate,
	explain = Validation.explain,
	expand = Validation.expand,
	rowPins = RowPins,
	prejudge = Prejudge,
	design = Design,
}
