import Foundation

// Static export stylesheet from the existing macOS renderer. Never loaded as app UI.
extension DocumentExport {
  static let stylesheet = #"""
          :root {
              color-scheme: light;
              --page-bg: #f4efe7;
              --paper-bg: #fffdf8;
              --paper-border: rgba(120, 92, 56, 0.14);
              --text: #2f261d;
              --text-soft: #6d5f51;
              --heading: #1f1914;
              --link: #b15d1a;
              --link-hover: #8e470f;
              --divider: rgba(47, 38, 29, 0.12);
              --code-bg: rgba(55, 41, 27, 0.07);
              --pre-bg: #2a221c;
              --pre-text: #f7efe5;
              --blockquote-border: rgba(177, 93, 26, 0.35);
              --blockquote-bg: rgba(177, 93, 26, 0.06);
              --tag-bg: rgba(177, 93, 26, 0.08);
              --tag-border: rgba(177, 93, 26, 0.16);
          }

          * { box-sizing: border-box; }
          html, body { margin: 0; padding: 0; }
          body {
              background:
                  radial-gradient(circle at top left, rgba(255, 205, 142, 0.14), transparent 32%),
                  radial-gradient(circle at top right, rgba(197, 226, 190, 0.12), transparent 30%),
                  linear-gradient(180deg, #f7f2ea 0%, var(--page-bg) 100%);
              color: var(--text);
              font: 17px/1.72 ui-serif, Georgia, "Times New Roman", "Songti SC", "Noto Serif SC", serif;
              padding: 40px 24px 56px;
          }

          .export-page {
              max-width: 860px;
              margin: 0 auto;
              background: var(--paper-bg);
              border: 1px solid var(--paper-border);
              border-radius: 24px;
              box-shadow: 0 22px 64px rgba(53, 39, 26, 0.12);
              padding: 42px 52px 56px;
          }

          .export-header {
              margin-bottom: 30px;
              padding-bottom: 18px;
              border-bottom: 1px solid var(--divider);
          }

          .export-title {
              margin: 0;
              font-size: 34px;
              line-height: 1.18;
              color: var(--heading);
          }

          .export-meta {
              margin-top: 10px;
              color: var(--text-soft);
              font-size: 13px;
              font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
          }

          .export-content > *:first-child { margin-top: 0; }
          .export-content h1,
          .export-content h2,
          .export-content h3,
          .export-content h4,
          .export-content h5,
          .export-content h6 {
              color: var(--heading);
              margin: 1.4em 0 0.55em;
              line-height: 1.22;
          }

          .export-content h1 { font-size: 2.1em; }
          .export-content h2 { font-size: 1.62em; }
          .export-content h3 { font-size: 1.3em; }
          .export-content p,
          .export-content ul,
          .export-content ol,
          .export-content blockquote,
          .export-content pre,
          .export-content table {
              margin: 0 0 1.05em;
          }

          .export-content a {
              color: var(--link);
              text-decoration: none;
              border-bottom: 1px solid rgba(177, 93, 26, 0.28);
          }

          .export-content a:hover {
              color: var(--link-hover);
              border-bottom-color: rgba(142, 71, 15, 0.42);
          }

          .export-content hr {
              border: none;
              border-top: 1px solid var(--divider);
              margin: 1.8em 0;
          }

          .export-content .task-list-item { list-style: none; margin-left: -1.25em; }
          .export-content .task-list-item::marker { content: ""; }
          .export-content .task-list-item > p { margin: 0.12em 0; }
          .export-content .preview-task-checkbox { width: 1em; height: 1em; margin: 0 0.55em 0 0; vertical-align: baseline; accent-color: #775a3d; }
          .export-content .export-task-heading { font-weight: 700; line-height: 1.28; }
          .export-content [data-heading-level="1"] > .export-task-heading,
          .export-content [data-heading-level="1"] > p > .export-task-heading { font-size: 2em; }
          .export-content [data-heading-level="2"] > .export-task-heading,
          .export-content [data-heading-level="2"] > p > .export-task-heading { font-size: 1.55em; }
          .export-content [data-heading-level="3"] > .export-task-heading,
          .export-content [data-heading-level="3"] > p > .export-task-heading { font-size: 1.3em; }
          .export-content [data-heading-level="4"] > .export-task-heading,
          .export-content [data-heading-level="4"] > p > .export-task-heading { font-size: 1.12em; }
          .export-content [data-heading-level="5"] > .export-task-heading,
          .export-content [data-heading-level="5"] > p > .export-task-heading { font-size: 1em; }
          .export-content [data-heading-level="6"] > .export-task-heading,
          .export-content [data-heading-level="6"] > p > .export-task-heading { font-size: 0.92em; }
          .export-content .task-list-checked > .export-task-heading,
          .export-content .task-list-checked > p > .export-task-heading { text-decoration: line-through; }

          .export-content blockquote {
              padding: 0.9em 1.1em;
              border-left: 4px solid var(--blockquote-border);
              background: var(--blockquote-bg);
              border-radius: 0 14px 14px 0;
              color: var(--text-soft);
          }

          .export-content code {
              background: var(--code-bg);
              padding: 0.16em 0.42em;
              border-radius: 7px;
              font-size: 0.92em;
              font-family: ui-monospace, "SFMono-Regular", "SF Mono", Menlo, Monaco, Consolas, "Liberation Mono", "Courier New", monospace;
          }

          .export-content pre {
              background: var(--pre-bg);
              color: var(--pre-text);
              padding: 1em 1.08em;
              border-radius: 16px;
              overflow: auto;
          }

          .export-content pre code {
              background: transparent;
              padding: 0;
              color: inherit;
          }

          .export-content img {
              max-width: 100%;
              height: auto;
              border-radius: 14px;
              box-shadow: 0 14px 34px rgba(43, 32, 22, 0.12);
          }

          .export-content table {
              width: 100%;
              border-collapse: collapse;
              overflow: hidden;
              border-radius: 14px;
              border: 1px solid var(--divider);
          }

          .export-content .tableWrapper {
              max-width: 100%;
              overflow-x: auto;
              margin-bottom: 1.05em;
          }

          .export-content th,
          .export-content td {
              border-bottom: 1px solid var(--divider);
              padding: 10px 12px;
              text-align: left;
              overflow-wrap: anywhere;
          }

          .export-inline-resource,
          .export-omitted {
              display: inline-flex;
              align-items: center;
              gap: 8px;
              padding: 0.28em 0.72em;
              border-radius: 999px;
              background: var(--tag-bg);
              border: 1px solid var(--tag-border);
              color: var(--text-soft);
              font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
              font-size: 0.92em;
          }

          .export-omitted {
              display: block;
              margin: 1em 0;
              border-radius: 18px;
              padding: 1em 1.05em;
          }

          .export-omitted-badge,
          .export-inline-resource-badge {
              background: rgba(177, 93, 26, 0.12);
              color: var(--link);
              border-radius: 999px;
              padding: 0.18em 0.56em;
              font-size: 0.84em;
              white-space: nowrap;
          }

          .export-omitted figcaption {
              display: flex;
              flex-direction: column;
              gap: 4px;
          }

          .export-omitted-path {
              font-size: 0.85em;
              color: var(--text-soft);
              word-break: break-all;
          }

          .export-content [data-type="taskList"] { list-style: none; padding-left: 1.5em; }
          .export-content [data-type="taskItem"] { display: flex; align-items: baseline; gap: .5em; }
          .export-content [data-type="taskItem"] > div { flex: 1; min-width: 0; }
          .export-content [data-type="taskItem"] > label { margin-left: -1.5em; }
          .export-content [data-type="taskItem"] > div > p:first-child { margin-bottom: .12em; }
          .export-content [data-type="taskItem"][data-checked="true"] > div > p:first-child { text-decoration: line-through; }
          .export-content .export-math { border-radius: 0; box-shadow: none; vertical-align: middle; }
          .export-content .export-block-math { text-align: center; margin: 1em 0; overflow-x: auto; }
          .export-content th { background: rgba(177,93,26,.06); }
          .export-content td > p:last-child, .export-content th > p:last-child { margin-bottom: 0; }
          @media(max-width: 600px) { body { padding: 16px 8px; } .export-page { padding: 24px 20px; } }
          .export-content [data-type="taskItem"][data-heading-level="1"] > div > p:first-child { font-size: 2em; font-weight: 700; line-height: 1.28; }
          .export-content [data-type="taskItem"][data-heading-level="2"] > div > p:first-child { font-size: 1.55em; font-weight: 700; line-height: 1.28; }
          .export-content [data-type="taskItem"][data-heading-level="3"] > div > p:first-child { font-size: 1.3em; font-weight: 700; line-height: 1.28; }
          .export-content [data-type="taskItem"][data-heading-level="4"] > div > p:first-child { font-size: 1.12em; font-weight: 700; line-height: 1.28; }
          .export-content [data-type="taskItem"][data-heading-level="5"] > div > p:first-child { font-size: 1em; font-weight: 700; line-height: 1.28; }
          .export-content [data-type="taskItem"][data-heading-level="6"] > div > p:first-child { font-size: .92em; font-weight: 700; line-height: 1.28; }
    """#
}
