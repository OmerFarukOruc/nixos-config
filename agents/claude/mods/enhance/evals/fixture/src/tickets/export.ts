export async function exportTickets(account: string): Promise<string> {
  return `id,subject\n1,Welcome ${account}\n`
}
