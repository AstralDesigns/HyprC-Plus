import React, { useEffect, useMemo, useRef, useState } from 'react';
import mermaid from 'mermaid';
import {
  Network, Copy, Check, AlertCircle, Workflow, GitBranch, PieChart, Columns3,
  CalendarRange, Users, Boxes, Waypoints, Milestone, Table, Binary, Braces,
} from 'lucide-react';
import { bridge } from '../bridge';

let mermaidInitialized = false;

/** Map a mermaid source to a human label + icon by its leading diagram keyword. */
function detectDiagram(code: string): { title: string; Icon: React.ComponentType<{ size?: number | string; color?: string }> } {
  const src = code.trim();
  const first = (src.match(/^\s*([A-Za-z][\w-]*)/)?.[1] || '').toLowerCase();
  if (/^(f?graph|flowchart)$/.test(first)) return { title: 'Flowchart', Icon: Workflow };
  if (first === 'sequencediagram') return { title: 'Sequence diagram', Icon: Users };
  if (first === 'gantt') return { title: 'Gantt chart', Icon: CalendarRange };
  if (first === 'pie') return { title: 'Pie chart', Icon: PieChart };
  if (first === 'classdiagram') return { title: 'Class diagram', Icon: Boxes };
  if (/^statediagram/.test(first)) return { title: 'State diagram', Icon: GitBranch };
  if (first === 'erdiagram') return { title: 'Entity relationship', Icon: Table };
  if (first === 'journey') return { title: 'User journey', Icon: Milestone };
  if (first === 'quadrantchart') return { title: 'Quadrant chart', Icon: Columns3 };
  if (first === 'mindmap') return { title: 'Mindmap', Icon: Waypoints };
  if (first === 'timeline') return { title: 'Timeline', Icon: Milestone };
  if (first === 'gitgraph') return { title: 'Git graph', Icon: GitBranch };
  if (first === 'xychart-beta') return { title: 'XY chart', Icon: Columns3 };
  if (first === 'packet') return { title: 'Packet diagram', Icon: Binary };
  if (first === 'architecture-beta' || first === 'architecture') return { title: 'Architecture', Icon: Network };
  if (first === 'block') return { title: 'Block diagram', Icon: Boxes };
  if (first === 'sankey-beta' || first === 'sankey') return { title: 'Sankey diagram', Icon: Waypoints };
  if (first === 'requirementdiagram') return { title: 'Requirement diagram', Icon: Braces };
  return { title: 'Diagram', Icon: Network };
}

function ensureMermaidInit() {
  if (mermaidInitialized) return;
  mermaidInitialized = true;
  mermaid.initialize({
    startOnLoad: false,
    theme: 'dark',
    themeVariables: {
      darkMode: true,
      background: 'transparent',
      primaryColor: '#a0c9dc',
      primaryTextColor: '#e4eef3',
      primaryBorderColor: '#a0c9dc',
      lineColor: '#a0c9dc',
      secondaryColor: '#20343d',
      tertiaryColor: '#162329',
      edgeLabelBackground: '#1d343c',
      nodeBorder: '#a0c9dc',
      clusterBkg: 'rgba(29, 52, 60, 0.4)',
      clusterBorder: '#a0c9dc',
      fontFamily: 'inherit',
    },
    securityLevel: 'loose',
    flowchart: {
      htmlLabels: true,
      curve: 'basis',
      useMaxWidth: true,
    },
  });
}

export const MermaidDiagram: React.FC<{ code: string }> = ({ code }) => {
  const [svg, setSvg] = useState<string>('');
  const [error, setError] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const containerRef = useRef<HTMLDivElement>(null);
  const idRef = useRef(`mermaid-${Math.random().toString(36).slice(2, 9)}`);
  const { title, Icon } = useMemo(() => detectDiagram(code), [code]);

  useEffect(() => {
    ensureMermaidInit();
    let isMounted = true;
    const cleanCode = code.trim();

    if (!cleanCode) {
      setSvg('');
      setError(null);
      return;
    }

    const renderDiagram = async () => {
      try {
        const renderId = `${idRef.current}-${Date.now()}`;
        const { svg: renderedSvg } = await mermaid.render(renderId, cleanCode);
        if (isMounted) {
          setSvg(renderedSvg);
          setError(null);
        }
      } catch (err: any) {
        if (isMounted) {
          setError(err?.message || 'Mermaid syntax error');
          setSvg('');
        }
      }
    };

    renderDiagram();

    return () => {
      isMounted = false;
    };
  }, [code]);

  const handleCopy = async () => {
    if (await bridge.copyToClipboard(code)) {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    }
  };

  return (
    <div className="mermaid-card animate-fade-in">
      <div className="mermaid-card-header">
        <div className="mermaid-card-title">
          <Icon size={12} color="var(--matugen-primary, #a0c9dc)" />
          <span>{title}</span>
        </div>
        <button
          type="button"
          className="mermaid-copy-btn"
          onClick={handleCopy}
          title="Copy diagram source"
        >
          {copied ? <Check size={11} color="var(--accent-green, #22c55e)" /> : <Copy size={11} />}
          <span>{copied ? 'Copied' : 'Copy'}</span>
        </button>
      </div>

      {svg ? (
        <div
          ref={containerRef}
          className="mermaid-svg-container"
          dangerouslySetInnerHTML={{ __html: svg }}
        />
      ) : error ? (
        <div className="mermaid-error-wrap">
          <div className="mermaid-error-msg">
            <AlertCircle size={12} color="var(--matugen-error, #ef4444)" />
            <span>{error}</span>
          </div>
          <pre className="mermaid-fallback-pre">
            <code>{code}</code>
          </pre>
        </div>
      ) : (
        <div className="mermaid-rendering-msg">Rendering {title.toLowerCase()}…</div>
      )}
    </div>
  );
};
