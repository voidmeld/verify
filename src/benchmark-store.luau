--!strict

local Module = require "./benchmark/store"
export type StoredMeasurement = Module.StoredMeasurement
export type Stored = Module.Stored
export type CompareMetric = Module.CompareMetric
export type SpreadMetric = Module.SpreadMetric
export type Rule = Module.Rule
export type CompareOptions = Module.CompareOptions
export type SpreadOptions = Module.SpreadOptions
export type Noise = Module.Noise
export type SpreadSummary = Module.SpreadSummary
return Module
