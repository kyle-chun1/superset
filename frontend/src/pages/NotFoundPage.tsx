import { Link } from 'react-router'

import { PageHeader } from '../components/PageHeader'

export function NotFoundPage() {
  return (
    <>
      <PageHeader title="Page not found" summary="There is nothing at this address." />
      <Link to="/">Go to Overview</Link>
    </>
  )
}
