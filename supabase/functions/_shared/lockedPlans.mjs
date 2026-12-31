// Row-locked plan writes. The SQL functions change one purchase, or refuse
// the write when the plans array changed after it was read.
// When those functions are not installed yet, the caller keeps the previous
// write so a function deploy before the migration still works.

function stalePlans(error) {
  return /Plans changed/i.test(error?.message || "");
}

export async function replacePlansLocked(admin, clientId, expectedPlans, nextPlans, slot = null) {
  for (let attempt = 0; attempt < 2; attempt++) {
    const { error } = await admin.rpc("replace_client_plans_locked", {
      p_client: clientId,
      p_expected: expectedPlans,
      p_next: nextPlans,
      p_slot: slot,
    });
    if (!error) return { locked: true };
    const missing = /replace_client_plans_locked|PGRST202|Could not find the function/i.test(error.message || "");
    if (missing) {
      const patch = { plans: nextPlans, ...(slot || {}) };
      const { error: writeErr } = await admin.from("clients").update(patch).eq("profile_id", clientId);
      if (writeErr) throw writeErr;
      return { locked: false };
    }
    if (!stalePlans(error) || attempt === 1) throw error;
    const { data: fresh, error: readErr } = await admin.from("clients").select("plans").eq("profile_id", clientId).maybeSingle();
    if (readErr) throw readErr;
    if (JSON.stringify(fresh?.plans ?? null) !== JSON.stringify(expectedPlans ?? null)) throw error;
  }
  throw new Error("Plans changed. Read them again.");
}

export async function patchPlanEntry(admin, clientId, key, patch, remove = []) {
  const { data, error } = await admin.rpc("patch_plan_entry", {
    p_client: clientId,
    p_key: key,
    p_patch: patch,
    p_remove: remove,
  });
  if (!error) return data;
  const missing = /patch_plan_entry|PGRST202|Could not find the function/i.test(error.message || "");
  if (!missing) throw error;
  return null;
}

export async function purchaseSubscriptionId(admin, clientId, key) {
  const { data, error } = await admin.rpc("purchase_subscription_id", {
    p_client: clientId,
    p_key: key,
  });
  if (!error) return data ?? null;
  const code = String(error.code || "");
  const missing = code === "PGRST202" || code === "42883"
    || /Could not find the function/i.test(error.message || "");
  if (!missing) throw error;
  return undefined;
}
