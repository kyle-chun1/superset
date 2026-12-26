import { useEffect } from 'react'

export function PageHeader({ title, summary }: { title: string; summary: string }) {
  useEffect(() => {
    document.title = `${title} · Superset`
  }, [title])

  return (
    <header className="page-header">
      <h1>{title}</h1>
      <p>{summary}</p>
    </header>
  )
}
