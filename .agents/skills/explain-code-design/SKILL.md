---
name: explain-code-design
description: 解释现有代码为什么这样设计，追踪业务约束、所有权、生命周期和替代方案。需要设计新架构或规划迁移时使用架构设计技能。
---

# Explain Code Design

Explain design as a causal result of concrete constraints. Do not substitute textbook benefit lists for the missing premise in the user's reasoning.

## Find the Real Question

Treat repeated follow-ups as evidence that an earlier explanation skipped a causal step. Identify the last premise the user accepts and the first transition they still dispute. Resolve that transition before adding more benefits or terminology.

Inspect the actual definitions, construction sites, call sites, mutation sites, and destruction or cleanup paths when the repository is available. Establish current behavior before discussing likely intent or improvements.

## Constraint-Driven Workflow

1. State the visible design choice precisely, such as storing a pointer member, introducing a service, separating a header, or using an identity map.
2. Identify the underlying need: what must persist, who needs access, what can change, what must remain consistent, and for how long.
3. Trace state ownership and lifetime: where the state lives, who creates it, who observes or mutates it, and who destroys or invalidates it.
4. Identify language, compiler, runtime, framework, protocol, or data-integrity constraints that limit the possible implementations.
5. Derive the current code shape as a short causal chain: because A, B is required; B imposes C; therefore the code uses D.
6. Classify every conclusion:
   - absolute constraint: violating it cannot compile or cannot satisfy required runtime behavior;
   - conditional necessity: required only after another design choice has been made;
   - engineering choice: one viable option among alternatives;
   - resulting benefit or cost: consequence, not the root cause.
7. Test the explanation with minimal counterfactuals. Remove the construct, move it to local scope, store by value, add indirection, or move ownership; state exactly what then fails or changes.
8. Compare viable alternatives against the same constraints. Explain when each alternative becomes preferable instead of declaring the current pattern universally best.
9. Return to the project and state what the choice reveals about module responsibility, coupling, cohesion, testability, and future change pressure.

## Explanation Rules

- Start from the user's code and accepted premises, not from a generic pattern definition.
- Never call a technique mandatory when a full include, different owner, PImpl, controller, value type, or other valid alternative exists. State the conditions that make it necessary.
- Separate "why this state must exist" from "why it is represented this way" and from "why this representation is placed in this file or module."
- Separate compile-time dependency, runtime ownership, and business responsibility; they are different kinds of coupling.
- Name the exact failure point: parser error, incomplete type, invalid layout, lost lifetime, stale reference, broken invariant, duplicated state, or increased rebuild scope.
- Use compact code variants or diagrams to expose the decisive difference. Avoid examples that merely repeat the original code.
- Explain current behavior before defects or refactoring opportunities, and label inferred intent as inference.
- If unfamiliar syntax blocks the design discussion, apply `explain-code-syntax` first, then resume the causal design explanation.
- Do not modify or refactor code unless explicitly requested.

## Preferred Response Shape

Use only what the question needs:

1. Current design choice
2. Underlying requirement
3. Causal chain
4. Necessity classification
5. Counterfactual check
6. Alternatives and tradeoffs
7. Project-level meaning

The explanation is complete when the user can predict how changing one premise changes the required code shape.
