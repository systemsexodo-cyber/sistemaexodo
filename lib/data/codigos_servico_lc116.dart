/// Item oficial da Lista de Serviços anexa à Lei Complementar nº 116/2003
/// (base do código `cTribNac` da NFS-e Nacional).
class CodigoServicoLc116 {
  final String codigo; // Ex: "05.01"
  final String descricao;

  const CodigoServicoLc116(this.codigo, this.descricao);

  /// Código normalizado de 6 dígitos para o padrão nacional (cTribNac).
  String get cTribNac => codigo.replaceAll('.', '').padRight(6, '0');

  String get label => '$codigo - $descricao';
}

/// Lista completa dos códigos de serviço da LC 116/2003.
const List<CodigoServicoLc116> codigosServicoLc116 = [
  // 1 - Informática e congêneres
  CodigoServicoLc116('01.01', 'Análise e desenvolvimento de sistemas'),
  CodigoServicoLc116('01.02', 'Programação'),
  CodigoServicoLc116('01.03', 'Processamento, armazenamento ou hospedagem de dados, textos, imagens, vídeos, páginas eletrônicas, aplicativos e sistemas de informação'),
  CodigoServicoLc116('01.04', 'Elaboração de programas de computadores, inclusive de jogos eletrônicos'),
  CodigoServicoLc116('01.05', 'Licenciamento ou cessão de direito de uso de programas de computação'),
  CodigoServicoLc116('01.06', 'Assessoria e consultoria em informática'),
  CodigoServicoLc116('01.07', 'Suporte técnico em informática, inclusive instalação, configuração e manutenção de programas de computação e bancos de dados'),
  CodigoServicoLc116('01.08', 'Planejamento, confecção, manutenção e atualização de páginas eletrônicas'),
  CodigoServicoLc116('01.09', 'Disponibilização, sem cessão definitiva, de conteúdos de áudio, vídeo, imagem e texto por meio da internet'),

  // 2 - Pesquisas e desenvolvimento
  CodigoServicoLc116('02.01', 'Serviços de pesquisas e desenvolvimento de qualquer natureza'),

  // 3 - Locação, cessão de direito de uso
  CodigoServicoLc116('03.02', 'Cessão de direito de uso de marcas e de sinais de propaganda'),
  CodigoServicoLc116('03.03', 'Exploração de salões de festas, centro de convenções, escritórios virtuais, stands, quadras esportivas, estádios, ginásios, auditórios e casas de espetáculos'),
  CodigoServicoLc116('03.04', 'Locação, sublocação, arrendamento, direito de passagem ou permissão de uso de ferrovia, rodovia, postes, cabos, dutos e condutos'),
  CodigoServicoLc116('03.05', 'Cessão de andaimes, palcos, coberturas e outras estruturas de uso temporário'),

  // 4 - Saúde, assistência médica e congêneres
  CodigoServicoLc116('04.01', 'Medicina e biomedicina'),
  CodigoServicoLc116('04.02', 'Análises clínicas, patologia, eletricidade médica, radioterapia, quimioterapia, ultrassonografia, ressonância magnética, radiologia e tomografia'),
  CodigoServicoLc116('04.03', 'Hospitais, clínicas, laboratórios, sanatórios, manicômios, casas de saúde, prontos-socorros e ambulatórios'),
  CodigoServicoLc116('04.04', 'Instrumentação cirúrgica'),
  CodigoServicoLc116('04.05', 'Acupuntura'),
  CodigoServicoLc116('04.06', 'Enfermagem, inclusive serviços auxiliares'),
  CodigoServicoLc116('04.07', 'Serviços farmacêuticos'),
  CodigoServicoLc116('04.08', 'Terapia ocupacional, fisioterapia e fonoaudiologia'),
  CodigoServicoLc116('04.09', 'Terapias de qualquer espécie destinadas ao tratamento físico, orgânico e mental'),
  CodigoServicoLc116('04.10', 'Nutrição'),
  CodigoServicoLc116('04.11', 'Obstetrícia'),
  CodigoServicoLc116('04.12', 'Odontologia'),
  CodigoServicoLc116('04.13', 'Ortóptica'),
  CodigoServicoLc116('04.14', 'Próteses sob encomenda'),
  CodigoServicoLc116('04.15', 'Psicanálise'),
  CodigoServicoLc116('04.16', 'Psicologia'),
  CodigoServicoLc116('04.17', 'Casas de repouso e de recuperação, creches e asilos'),
  CodigoServicoLc116('04.18', 'Inseminação artificial, fertilização in vitro e congêneres'),
  CodigoServicoLc116('04.19', 'Bancos de sangue, leite, pele, olhos, óvulos, sêmen e congêneres'),
  CodigoServicoLc116('04.20', 'Coleta de sangue, leite, tecidos, sêmen, órgãos e materiais biológicos'),
  CodigoServicoLc116('04.21', 'Unidade de atendimento, assistência ou tratamento móvel'),
  CodigoServicoLc116('04.22', 'Planos de medicina de grupo ou individual e convênios'),
  CodigoServicoLc116('04.23', 'Outros planos de saúde'),

  // 5 - Medicina e assistência veterinária / Pet
  CodigoServicoLc116('05.01', 'Medicina veterinária e zootecnia'),
  CodigoServicoLc116('05.02', 'Hospitais, clínicas, ambulatórios, prontos-socorros e congêneres na área veterinária'),
  CodigoServicoLc116('05.03', 'Laboratórios de análise na área veterinária'),
  CodigoServicoLc116('05.04', 'Inseminação artificial, fertilização in vitro e congêneres (veterinária)'),
  CodigoServicoLc116('05.05', 'Bancos de sangue e de órgãos e congêneres (veterinária)'),
  CodigoServicoLc116('05.06', 'Coleta de sangue, leite, tecidos, sêmen, órgãos e materiais biológicos (veterinária)'),
  CodigoServicoLc116('05.07', 'Unidade de atendimento, assistência ou tratamento móvel (veterinária)'),
  CodigoServicoLc116('05.08', 'Guarda, tratamento, amestramento, embelezamento (banho e tosa), alojamento e congêneres'),
  CodigoServicoLc116('05.09', 'Planos de atendimento e assistência médico-veterinária'),

  // 6 - Cuidados pessoais, estética, atividades físicas
  CodigoServicoLc116('06.01', 'Barbearia, cabeleireiros, manicuros, pedicuros e congêneres'),
  CodigoServicoLc116('06.02', 'Esteticistas, tratamento de pele, depilação e congêneres'),
  CodigoServicoLc116('06.03', 'Banhos, duchas, sauna, massagens e congêneres'),
  CodigoServicoLc116('06.04', 'Ginástica, dança, esportes, natação, artes marciais e demais atividades físicas'),
  CodigoServicoLc116('06.05', 'Centros de emagrecimento, spa e congêneres'),
  CodigoServicoLc116('06.06', 'Aplicação de tatuagens, piercings e congêneres'),

  // 7 - Engenharia, arquitetura, construção civil, limpeza
  CodigoServicoLc116('07.01', 'Engenharia, agronomia, agrimensura, arquitetura, geologia, urbanismo e paisagismo'),
  CodigoServicoLc116('07.02', 'Execução, por administração, empreitada ou subempreitada, de obras de construção civil, hidráulica ou elétrica'),
  CodigoServicoLc116('07.03', 'Elaboração de planos diretores, estudos de viabilidade, estudos organizacionais e outros relacionados com obras e serviços de engenharia'),
  CodigoServicoLc116('07.04', 'Demolição'),
  CodigoServicoLc116('07.05', 'Reparação, conservação e reforma de edifícios, estradas, pontes, portos e congêneres'),
  CodigoServicoLc116('07.06', 'Colocação e instalação de tapetes, carpetes, assoalhos, cortinas, revestimentos de parede, vidros, divisórias e placas de gesso'),
  CodigoServicoLc116('07.07', 'Recuperação, raspagem, polimento e lustração de pisos'),
  CodigoServicoLc116('07.08', 'Calafetação'),
  CodigoServicoLc116('07.09', 'Varrição, coleta, remoção, incineração, tratamento, reciclagem, separação e destinação final de lixo, rejeitos e resíduos'),
  CodigoServicoLc116('07.10', 'Limpeza, manutenção e conservação de vias e logradouros públicos, imóveis, chaminés, piscinas, parques e jardins'),
  CodigoServicoLc116('07.11', 'Decoração e jardinagem, inclusive corte e poda de árvores'),
  CodigoServicoLc116('07.12', 'Controle e tratamento de efluentes de qualquer natureza e de agentes físicos, químicos e biológicos'),
  CodigoServicoLc116('07.13', 'Dedetização, desinfecção, desinsetização, imunização, higienização, desratização e pulverização'),
  CodigoServicoLc116('07.16', 'Florestamento, reflorestamento, semeadura, adubação, reparação de solo e plantio'),
  CodigoServicoLc116('07.17', 'Escoramento, contenção de encostas e serviços congêneres'),
  CodigoServicoLc116('07.18', 'Limpeza e dragagem de rios, portos, canais, baías, lagos, lagoas, represas e açudes'),
  CodigoServicoLc116('07.19', 'Acompanhamento e fiscalização da execução de obras de engenharia, arquitetura e urbanismo'),
  CodigoServicoLc116('07.20', 'Aerofotogrametria, cartografia, mapeamento, levantamentos topográficos, batimétricos, geográficos e geodésicos'),
  CodigoServicoLc116('07.21', 'Pesquisa, perfuração, cimentação, mergulho, perfilagem, concretação, testemunhagem e outros serviços relacionados com petróleo e gás'),
  CodigoServicoLc116('07.22', 'Nucleação e bombardeamento de nuvens'),

  // 8 - Educação, ensino, orientação pedagógica
  CodigoServicoLc116('08.01', 'Ensino regular pré-escolar, fundamental, médio e superior'),
  CodigoServicoLc116('08.02', 'Instrução, treinamento, orientação pedagógica e educacional, avaliação de conhecimentos de qualquer natureza'),

  // 9 - Hospedagem, turismo, viagens
  CodigoServicoLc116('09.01', 'Hospedagem de qualquer natureza em hotéis, apart-service condominiais, flat, apart-hotéis, hotéis residência, pensões e pousadas'),
  CodigoServicoLc116('09.02', 'Agenciamento, organização, promoção, intermediação e execução de programas de turismo, passeios, viagens e excursões'),
  CodigoServicoLc116('09.03', 'Guias de turismo'),

  // 10 - Intermediação e congêneres
  CodigoServicoLc116('10.01', 'Agenciamento, corretagem ou intermediação de câmbio, seguros, cartões de crédito, planos de saúde e previdência privada'),
  CodigoServicoLc116('10.02', 'Agenciamento, corretagem ou intermediação de títulos em geral, valores mobiliários e contratos'),
  CodigoServicoLc116('10.03', 'Agenciamento, corretagem ou intermediação de direitos de propriedade industrial, artística ou literária'),
  CodigoServicoLc116('10.04', 'Agenciamento, corretagem ou intermediação de contratos de arrendamento mercantil (leasing), franquia (franchising) e faturização (factoring)'),
  CodigoServicoLc116('10.05', 'Agenciamento, corretagem ou intermediação de bens móveis ou imóveis'),
  CodigoServicoLc116('10.06', 'Agenciamento marítimo'),
  CodigoServicoLc116('10.07', 'Agenciamento de notícias'),
  CodigoServicoLc116('10.08', 'Agenciamento de publicidade e propaganda, inclusive o agenciamento de veiculação'),
  CodigoServicoLc116('10.09', 'Representação de qualquer natureza, inclusive comercial'),
  CodigoServicoLc116('10.10', 'Distribuição de bens de terceiros'),

  // 11 - Guarda, estacionamento, vigilância
  CodigoServicoLc116('11.01', 'Guarda e estacionamento de veículos terrestres automotores, de aeronaves e de embarcações'),
  CodigoServicoLc116('11.02', 'Vigilância, segurança ou monitoramento de bens, pessoas e semoventes'),
  CodigoServicoLc116('11.03', 'Escolta, inclusive de veículos e cargas'),
  CodigoServicoLc116('11.04', 'Armazenamento, depósito, carga, descarga, arrumação e guarda de bens de qualquer espécie'),

  // 12 - Diversões, lazer, entretenimento
  CodigoServicoLc116('12.01', 'Espetáculos teatrais'),
  CodigoServicoLc116('12.02', 'Exibições cinematográficas'),
  CodigoServicoLc116('12.03', 'Espetáculos circenses'),
  CodigoServicoLc116('12.04', 'Programas de auditório'),
  CodigoServicoLc116('12.05', 'Parques de diversões, centros de lazer e congêneres'),
  CodigoServicoLc116('12.06', 'Boates, taxi-dancing e congêneres'),
  CodigoServicoLc116('12.07', 'Shows, ballet, danças, desfiles, bailes, óperas, concertos e recitais'),
  CodigoServicoLc116('12.08', 'Feiras, exposições, congressos e congêneres'),
  CodigoServicoLc116('12.09', 'Bilhares, boliches e diversões eletrônicas ou não'),
  CodigoServicoLc116('12.10', 'Corridas e competições de animais'),
  CodigoServicoLc116('12.11', 'Competições esportivas ou de destreza física ou intelectual'),
  CodigoServicoLc116('12.12', 'Execução de música'),
  CodigoServicoLc116('12.13', 'Produção de eventos, espetáculos, entrevistas, shows, ballet, danças, desfiles, bailes e teatros'),
  CodigoServicoLc116('12.14', 'Fornecimento de música para ambientes fechados ou não'),
  CodigoServicoLc116('12.15', 'Desfiles de blocos carnavalescos ou folclóricos, trios elétricos e congêneres'),
  CodigoServicoLc116('12.16', 'Exibição de filmes, entrevistas, musicais, espetáculos, shows e concertos'),
  CodigoServicoLc116('12.17', 'Recreação e animação, inclusive em festas e eventos de qualquer natureza'),

  // 13 - Fonografia, fotografia, cinematografia e reprografia
  CodigoServicoLc116('13.02', 'Fonografia ou gravação de sons, inclusive trucagem, dublagem, mixagem e congêneres'),
  CodigoServicoLc116('13.03', 'Fotografia e cinematografia, inclusive revelação, ampliação, cópia, reprodução e trucagem'),
  CodigoServicoLc116('13.04', 'Reprografia, microfilmagem e digitalização'),
  CodigoServicoLc116('13.05', 'Composição gráfica, inclusive confecção de impressos gráficos, fotocomposição, clicheria, zincografia e litografia'),

  // 14 - Serviços relativos a bens de terceiros (oficina, manutenção, conserto, instalação)
  CodigoServicoLc116('14.01', 'Lubrificação, limpeza, lustração, revisão, carga e recarga, conserto, restauração, blindagem, manutenção e conservação de máquinas, veículos, aparelhos e equipamentos'),
  CodigoServicoLc116('14.02', 'Assistência técnica'),
  CodigoServicoLc116('14.03', 'Recondicionamento de motores'),
  CodigoServicoLc116('14.04', 'Recauchutagem ou regeneração de pneus'),
  CodigoServicoLc116('14.05', 'Restauração, recondicionamento, acondicionamento, pintura, beneficiamento, lavagem, secagem, tingimento, galvanoplastia, anodização, corte e polimento de objetos'),
  CodigoServicoLc116('14.06', 'Instalação e montagem de aparelhos, máquinas e equipamentos, inclusive montagem industrial'),
  CodigoServicoLc116('14.07', 'Colocação de molduras e congêneres'),
  CodigoServicoLc116('14.08', 'Encadernação, gravação e douração de livros, revistas e congêneres'),
  CodigoServicoLc116('14.09', 'Alfaiataria e costura'),
  CodigoServicoLc116('14.10', 'Tinturaria e lavanderia'),
  CodigoServicoLc116('14.11', 'Tapeçaria e reforma de estofamentos em geral'),
  CodigoServicoLc116('14.12', 'Funilaria e lanternagem'),
  CodigoServicoLc116('14.13', 'Carpintaria e serralheria'),
  CodigoServicoLc116('14.14', 'Guincho intramunicipal, guindaste e içamento'),

  // 15 - Bancários, financeiros e cobrança
  CodigoServicoLc116('15.01', 'Administração de fundos quaisquer, de consórcio, de cartão de crédito ou débito e congêneres'),
  CodigoServicoLc116('15.10', 'Serviços relacionados a cobranças, recebimentos ou pagamentos em geral'),

  // 16 - Transporte municipal
  CodigoServicoLc116('16.01', 'Serviços de transporte coletivo municipal rodoviário, metroviário, ferroviário e aquaviário de passageiros'),
  CodigoServicoLc116('16.02', 'Outros serviços de transporte de natureza municipal'),

  // 17 - Apoio técnico, administrativo, jurídico, contábil, comercial
  CodigoServicoLc116('17.01', 'Assessoria ou consultoria de qualquer natureza, análise, exame, pesquisa, coleta, compilação e fornecimento de dados'),
  CodigoServicoLc116('17.02', 'Datilografia, digitação, estenografia, expediente, secretaria em geral, resposta audível, redação, edição e revisão'),
  CodigoServicoLc116('17.03', 'Planejamento, coordenação, programação ou organização técnica, financeira ou administrativa'),
  CodigoServicoLc116('17.04', 'Recrutamento, agenciamento, seleção e colocação de mão-de-obra'),
  CodigoServicoLc116('17.05', 'Fornecimento de mão-de-obra, mesmo em caráter temporário'),
  CodigoServicoLc116('17.06', 'Propaganda e publicidade, inclusive promoção de vendas, planejamento de campanhas e elaboração de desenhos e textos'),
  CodigoServicoLc116('17.08', 'Franquia (franchising)'),
  CodigoServicoLc116('17.09', 'Perícias, laudos, exames técnicos e análises técnicas'),
  CodigoServicoLc116('17.10', 'Planejamento, organização e administração de feiras, exposições, congressos e congêneres'),
  CodigoServicoLc116('17.11', 'Organização de festas e recepções; bufê'),
  CodigoServicoLc116('17.12', 'Administração em geral, inclusive de bens e negócios de terceiros'),
  CodigoServicoLc116('17.13', 'Leilão e congêneres'),
  CodigoServicoLc116('17.14', 'Advocacia'),
  CodigoServicoLc116('17.15', 'Arbitragem de qualquer espécie, inclusive jurídica'),
  CodigoServicoLc116('17.16', 'Auditoria'),
  CodigoServicoLc116('17.17', 'Análise de Organização e Métodos'),
  CodigoServicoLc116('17.18', 'Atuária e cálculos técnicos de qualquer natureza'),
  CodigoServicoLc116('17.19', 'Contabilidade, inclusive serviços técnicos e auxiliares'),
  CodigoServicoLc116('17.20', 'Consultoria e assessoria econômica ou financeira'),
  CodigoServicoLc116('17.21', 'Estatística'),
  CodigoServicoLc116('17.22', 'Cobrança em geral'),
  CodigoServicoLc116('17.23', 'Assessoria, análise, avaliação, atendimento, consulta, cadastro, seleção e gerenciamento de informações'),
  CodigoServicoLc116('17.24', 'Apresentação de palestras, conferências, seminários e congêneres'),
  CodigoServicoLc116('17.25', 'Inserção de textos, desenhos e outros materiais de propaganda e publicidade em qualquer meio'),

  // 18 a 40 - Outros grupos comuns
  CodigoServicoLc116('18.01', 'Serviços de regulação de sinistros vinculados a contratos de seguros; inspeção e avaliação de riscos'),
  CodigoServicoLc116('19.01', 'Serviços de distribuição e venda de bilhetes e demais produtos de loteria, bingos, cartões, pules ou cupons de apostas'),
  CodigoServicoLc116('20.01', 'Serviços portuários, ferroportuários, utilização de porto, movimentação de passageiros e reboque'),
  CodigoServicoLc116('21.01', 'Serviços de registros públicos, cartorários e notariais'),
  CodigoServicoLc116('22.01', 'Serviços de exploração de rodovia mediante cobrança de preço ou pedágio'),
  CodigoServicoLc116('23.01', 'Serviços de programação e comunicação visual, desenho industrial e congêneres'),
  CodigoServicoLc116('24.01', 'Serviços de chaveiros, confecção de carimbos, placas, sinalização visual, banners, adesivos e congêneres'),
  CodigoServicoLc116('25.01', 'Funerais, inclusive fornecimento de caixão, urna ou esquifes'),
  CodigoServicoLc116('26.01', 'Serviços de coleta, remessa ou entrega de correspondências, documentos, objetos, bens ou valores'),
  CodigoServicoLc116('27.01', 'Serviços de assistência social'),
  CodigoServicoLc116('28.01', 'Serviços de avaliação de bens e serviços de qualquer natureza'),
  CodigoServicoLc116('29.01', 'Serviços de biblioteconomia'),
  CodigoServicoLc116('30.01', 'Serviços de biologia, biotecnologia e química'),
  CodigoServicoLc116('31.01', 'Serviços técnicos em edificações, eletrônica, eletrotécnica, mecânica, telecomunicações e congêneres'),
  CodigoServicoLc116('32.01', 'Serviços de desenhos técnicos'),
  CodigoServicoLc116('33.01', 'Serviços de desembaraço aduaneiro, comissários, despachantes e congêneres'),
  CodigoServicoLc116('34.01', 'Serviços de investigações particulares, detetives e congêneres'),
  CodigoServicoLc116('35.01', 'Serviços de reportagem, assessoria de imprensa, jornalismo e relações públicas'),
  CodigoServicoLc116('36.01', 'Serviços de meteorologia'),
  CodigoServicoLc116('37.01', 'Serviços de artistas, atletas, modelos e manequins'),
  CodigoServicoLc116('38.01', 'Serviços de museologia'),
  CodigoServicoLc116('39.01', 'Serviços de ourivesaria e lapidação'),
  CodigoServicoLc116('40.01', 'Obras de arte sob encomenda'),
];
