import { z } from "npm:zod@4.6.7";
import { invalidOutput } from "./phase-e.ts";

const shortText = z.string().trim().min(1).max(160).regex(/^[^\r\n]+$/u);
const versionID = z.literal([1, 2, 3]);
const uuid = z.uuid();
const pace = z.enum(["fast", "balanced", "calm"]);
const captions = z.enum(["full", "less"]);
const emphasis = z.enum(["normal", "strong"]);

export const editInputSchemas = {
  editRank: z.object({
    operation: z.literal("editRank"),
    versions: z.array(
      z.object({
        id: versionID,
        opening: shortText,
        hook: shortText,
        pace,
      }).strict(),
    ).length(3).refine((versions) =>
      new Set(versions.map(({ id }) => id)).size === 3
    ),
    evidence: z.object({
      source: z.enum(["history", "recent"]),
      notes: z.string().trim().min(1).max(1600),
    }).strict().optional(),
  }).strict(),
  editRequest: z.object({
    operation: z.literal("editRequest"),
    request: z.string().trim().min(1).max(500),
    shots: z.array(z.object({ id: uuid, title: shortText }).strict())
      .min(1).max(16),
    current: z.object({ openingShotID: uuid, pace, captions, emphasis })
      .strict(),
  }).strict().refine(({ shots, current }) => {
    const ids = new Set(shots.map(({ id }) => id.toLowerCase()));
    return ids.size === shots.length &&
      ids.has(current.openingShotID.toLowerCase());
  }),
};

const editOperation = z.discriminatedUnion("type", [
  z.object({ type: z.literal("pace"), value: pace }).strict(),
  z.object({ type: z.literal("captions"), value: captions }).strict(),
  z.object({ type: z.literal("opening"), shotID: uuid }).strict(),
  z.object({ type: z.literal("emphasis"), value: emphasis }).strict(),
]);

export const editOutputSchemas = {
  editRank: z.object({
    bestID: versionID,
    reason: z.string().trim().min(1).max(180).regex(/^[^\r\n\p{N}]+$/u),
  }).strict(),
  editRequest: z.object({
    operations: z.array(editOperation).max(4).refine((operations) =>
      new Set(operations.map(({ type }) => type)).size === operations.length
    ),
  }).strict(),
};

type EditOperation = keyof typeof editInputSchemas;
type EditInput = z.infer<(typeof editInputSchemas)[EditOperation]>;
export type EditOutput = z.infer<(typeof editOutputSchemas)[EditOperation]>;

export function isEditOperation(
  operation: unknown,
): operation is EditOperation {
  return operation === "editRank" || operation === "editRequest";
}

export function isEditInput<T extends { operation: string }>(
  input: T,
): input is Extract<T, EditInput> {
  return isEditOperation(input.operation);
}

export function validateEditOutput(
  value: unknown,
  input: EditInput,
): EditOutput {
  if (input.operation === "editRank") {
    return editOutputSchemas.editRank.parse(value);
  }
  const output = editOutputSchemas.editRequest.parse(value);
  const ids = new Set(input.shots.map(({ id }) => id.toLowerCase()));
  if (
    output.operations.some((operation) =>
      operation.type === "opening" && !ids.has(operation.shotID.toLowerCase())
    )
  ) invalidOutput("unknown_edit_shot");
  return output;
}

export const editPrompts = {
  editRank:
    "Compare the three proposed Reel versions. Pick one supplied ID and give one short line in plain words. Explain how its opening, hook or pace fits a relevant pattern in evidence.notes when supplied. Use the actual pattern without numerical claims. Never invent a past result or infer watch time from views, likes or reach. If evidence is absent or unrelated, describe what makes the proposed edit work. You have descriptions only. Do not claim to have watched the clips.",
  editRequest:
    "Interpret the creator's request only as a change to the supplied Reel. Set pace to fast for faster or calm for calmer. Set captions to less for less text. Match a requested opening to one supplied shot title and copy that shot ID. Set emphasis to strong for a stronger look. Include only requested changes. Return an empty operations list if the request is unsupported or ambiguous. Do not invent edits, shot IDs, captions or text.",
} satisfies Record<EditOperation, string>;
