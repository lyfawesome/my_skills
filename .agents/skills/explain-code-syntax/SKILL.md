---
name: explain-code-syntax
description: 逐步解释陌生的关键字、符号、声明、表达式、控制流和 API 调用，说明实际执行顺序与类型变化。跨文件追踪数据来源时使用执行路径技能。
---

# Explain Code Syntax

Make unfamiliar code mechanically legible. Explain what the written constructs mean and what executes, without turning a syntax question into an architecture essay.

## Workflow

1. Identify the language, runtime, and exact construct: declaration, definition, expression, command, control structure, type use, or invocation.
2. State the snippet's literal effect in plain language. Separate facts visible in code from intent inferred from names or context.
3. Parse every non-obvious token at the level the user needs: keywords, operators, punctuation, grouping, member access, template syntax, parameters, and literals.
4. Walk through evaluation and control flow in execution order. State inputs, intermediate values and types, conversions, outputs, mutations, and discarded results.
5. Distinguish language syntax from library APIs, framework conventions, shell commands, and project-defined identifiers.
6. Use one small concrete trace when it makes indexing, branching, filtering, parsing, mutation, or object construction visible.
7. Explain scope, lifetime, ownership, error propagation, and side effects only as far as they determine the construct's runtime behavior.
8. End with the shortest accurate statement of what the code does.

## Standards

- Do not skip a symbol as "obvious" when it may be the unfamiliar part.
- Distinguish declaration, definition, initialization, registration, invocation, and execution.
- Distinguish static access from instance access, types from objects, and pointers or references from the objects they designate.
- For conditions, preserve short-circuit behavior and early returns. For calls, identify overload-relevant argument and return types when material.
- If a project identifier determines behavior, inspect its definition and nearby call sites rather than guessing from its name.
- Answer narrow follow-ups directly and reconnect them to the containing expression.
- Do not present generic design benefits or refactoring advice unless the user asks. If the real question becomes "why is it designed this way?", apply `explain-code-design`.
- Do not modify code unless explicitly requested.

## Response Shape

Use only the sections that help:

1. Literal outcome
2. Syntax and symbols
3. Execution order
4. Concrete trace
5. Scope, lifetime, and side effects
6. Net result
