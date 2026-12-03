# Module Template

Every module README in this course follows the same 11-section structure, so learners always know where to find architecture, trade-offs, practice, and interview preparation. Copy this file when you create a new module, keep the headings and their order exactly as shown, and replace the guidance text.

Lesson READMEs hold the detailed, step-by-step teaching. The module README ties the lessons together: it summarises and links to lessons instead of repeating them.

---

## Skeleton

Copy everything inside the block below into `NN-module-name/README.md`.

````markdown
# Module N: Title

**Duration:** ~X hours | **Level:** Beginner/Intermediate/Advanced | **Prerequisites:** ...

## 1. Overview and Learning Objectives

Two or three sentences: what this module covers and why it matters in real work.

### Visual Workflow Connection

Which stages of Write → Init → Plan → Apply → Destroy this module deepens.
Link to the matching section of the Visual Workflow Guide.

### Learning Objectives

By the end of this module, you will be able to:

- Action-verb objective (explain, build, design, compare, troubleshoot)

## 2. Core Concepts and Architecture

5–8 key ideas that connect the lessons. Each idea gets a short paragraph and a
link to the lesson that teaches it in depth.

## 3. Architecture Diagrams

Two or three Mermaid diagrams (flowchart, sequenceDiagram, or stateDiagram-v2).
Put one sentence before each diagram saying what to look for.

```mermaid
flowchart LR
    A[Write] --> B[Init] --> C[Plan] --> D[Apply]
```

## 4. Real-World Engineering Scenarios

3–4 scenarios, each with the same three parts:

- **Situation:** what the team is trying to do
- **What goes wrong:** the failure without good Terraform practice
- **Terraform answer:** the approach from this module, with a lesson link

## 5. Design Decisions and Trade-offs

| Decision | Option A | Option B | Choose A when... | Choose B when... |
|----------|----------|----------|------------------|------------------|

## 6. Technology Comparisons

One or more comparison tables of tools or approaches. Compare on the
dimensions that matter for the decision, not marketing features.

## 7. Best Practices and Anti-patterns

### Best Practices

- Do this, because...

### Anti-patterns

| Anti-pattern | Why it hurts | Do this instead |
|--------------|--------------|-----------------|

## 8. Hands-on Examples

### Lessons

| # | Lesson | Description | Time |
|---|--------|-------------|------|

### Labs

Links to the module's `labs/mNN-*` directories with their cost.

### Quick Example

One short, self-contained HCL snippet that captures the module's main idea.

## 9. Practical Exercises

Link to `exercises.md`, then 3–5 scenario challenges that go beyond the lessons.

## 10. System Design Interview Questions

6–10 questions, from basic to senior level. Each one has a model answer
inside a collapsible block:

<details>
<summary><strong>Q1. Question text?</strong></summary>

Model answer: key points, trade-offs, and what a strong candidate mentions.

</details>

## 11. Official References and Further Reading

- [Official doc title](https://developer.hashicorp.com/terraform/...) - what it covers

## Next Steps

Link to the next module.
````

---

## Writing Rules

| Rule | Why |
|------|-----|
| Keep the 11 numbered headings and their order | Learners and CI checks rely on a predictable structure |
| Summarise and link to lessons; don't copy lesson content | One source of truth per topic |
| Match versions in [Supported Versions](./versions.md) (Terraform 1.11+, AWS provider 6.x) | Avoid contradictions between pages |
| Every diagram must render in GitHub and VS Code Mermaid preview | Broken diagrams look worse than none |
| Interview answers explain trade-offs, not just definitions | That is what system design interviews test |
| Link to official sources (HashiCorp, AWS) in section 11 | Official docs stay current as tools change |
