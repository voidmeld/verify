--!strict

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

return {
	seal = Seal.seal,
	bindReview = Seal.bindReview,
	validate = Validation.validate,
	explain = Validation.explain,
	expand = Validation.expand,
	rowPins = RowPins,
	prejudge = Prejudge,
}
