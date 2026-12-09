import { previewCsv } from './csvPreview'

const file = (text: string, name = 'people.csv') => new File([text], name, { type: 'text/csv' })

describe('previewCsv', () => {
  it('preview reads only the head of a big file', async () => {
    const row = 'ada@example.com,web form\n'
    const big = file(`email,consent\n${row.repeat(10_000)}`)
    const slice = vi.spyOn(big, 'slice')
    const text = vi.spyOn(big, 'text')
    const buffer = vi.spyOn(big, 'arrayBuffer')

    const preview = await previewCsv(big)

    expect(slice).toHaveBeenCalledWith(0, 64 * 1024)
    expect(text).not.toHaveBeenCalled()
    expect(buffer).not.toHaveBeenCalled()
    expect(preview.headers).toEqual(['email', 'consent'])
    expect(preview.rows).toHaveLength(5)
    expect(preview.rows[0]).toEqual(['ada@example.com', 'web form'])
  })

  it('a row cut inside a quoted cell at the 64 KiB edge is not returned', async () => {
    let text = 'email,note\n'
    const filler = 'f@example.com,ok\n'
    while (text.length + filler.length <= 64 * 1024 - 40) text += filler
    const fillerRows = (text.match(/\n/g)?.length ?? 1) - 1
    // A quoted cell that opens before the edge and closes well after it, with a line break in it.
    const cut = `cut@example.com,"${'q'.repeat(100)}\n${'q'.repeat(100)}"\n`
    const big = file(`${text}${cut}${filler.repeat(10)}`)
    expect(text.length).toBeLessThan(64 * 1024)
    expect(text.length + cut.length).toBeGreaterThan(64 * 1024)

    const preview = await previewCsv(big, 100_000)

    expect(preview.rows).toHaveLength(fillerRows)
    expect(preview.rows.at(-1)).toEqual(['f@example.com', 'ok'])
    expect(preview.rows.some((r) => r[0] === 'cut@example.com')).toBe(false)
  })

  it('preview strips a BOM and picks the delimiter as the server does', async () => {
    const semicolons = await previewCsv(file('﻿email;consent source\nada@example.com;web, form\n'))
    expect(semicolons.delimiter).toBe(';')
    expect(semicolons.headers).toEqual(['email', 'consent source'])
    expect(semicolons.rows).toEqual([['ada@example.com', 'web, form']])

    // Delimiters inside quotes do not count; a tie is a comma; a tab is never offered.
    const quoted = await previewCsv(file('"a;b;c",d\n1,2\n'))
    expect(quoted.delimiter).toBe(',')
    expect((await previewCsv(file('a;b,c\n1;2,3\n'))).delimiter).toBe(',')
    const tabs = await previewCsv(file('email\tconsent\nada@example.com\tweb\n'))
    expect(tabs.delimiter).toBe(',')
    expect(tabs.headers).toEqual(['email\tconsent'])
  })

  it('parses quoted cells, doubled quotes, embedded newlines, and CRLF', async () => {
    const preview = await previewCsv(
      file('email,note\r\n"ada@example.com","said ""hi""\nthen left"\r\n\r\nbob@example.com,plain\r\n'),
    )
    expect(preview.rows).toEqual([
      ['ada@example.com', 'said "hi"\nthen left'],
      ['bob@example.com', 'plain'],
    ])
  })

  it('duplicate and empty headers are reported', async () => {
    const preview = await previewCsv(file('email,tag,tag,,consent\nada@example.com,a,b,c,d\n'))
    expect(preview.problems).toEqual(
      expect.arrayContaining([
        { problem: 'duplicate_header', name: 'tag' },
        { problem: 'empty_header', name: '' },
      ]),
    )
    expect(preview.problems).toHaveLength(2)
    expect((await previewCsv(file('email,consent\n'))).problems).toEqual([])
  })

  it('a formula-escaped header duplicates its plain twin', async () => {
    const preview = await previewCsv(file("email,=x,'=x,'x,x\n"))
    expect(preview.problems).toEqual([{ problem: 'duplicate_header', name: '=x' }])
    // A leading quote before anything but a formula start is part of the name, not an escape.
    expect((await previewCsv(file("email,'x,x\n"))).problems).toEqual([])
    // `''=x` is the export of `'=x`, not of `=x`.
    expect((await previewCsv(file("email,=x,''=x\n"))).problems).toEqual([])
  })
})
